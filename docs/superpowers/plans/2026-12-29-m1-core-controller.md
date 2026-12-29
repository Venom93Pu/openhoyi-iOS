# OpenHOYI iPad M1（咖啡台核心中控）Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use `superpowers:subagent-driven-development` (recommended) or `superpowers:executing-plans` to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Build M1 of the standalone private iPad app (`openhoyi-ipad`) — delivering byte-exact HOYI coffee machine & 12-scale BLE protocol codecs, all safety/recovery/thermal state machines, bounded diagnostics, live/mock sandbox storage, CoreBluetooth driver, and the iPad-first SwiftUI core brewing workspace (Home, Live Extraction + Dynamic Island, Basic History, Device Connection & Machine Settings, Themes/Typography/Bilingual base, Mock mode).

**Architecture:** Standalone pure Swift 6 / SwiftUI private repository at `<repo-root>` (upstream `../openhoyi` stays 100% read-only; zero pushes to `boolean93/openhoyi`). Core logic is factored into zero-UI SwiftPM packages runnable immediately on macOS CLI via `swift test` without Xcode (**M1-A: Tasks 1–7**), layered beneath the `HoyiBluetooth` CoreBluetooth adapter and single-target iPadOS SwiftUI App (**M1-B: Tasks 8–10**, compiled and self-signed once Xcode is installed). Milestones M2 and M3 will follow as separate implementation plans building directly on these package interfaces.

**Tech Stack:** Swift 6.4+ (`actor`, `async/await`, `Swift Testing`), SwiftPM, `Foundation`/`CryptoKit`/`Security` (Keychain), `CoreBluetooth`, SwiftUI + `@Observable` (iPadOS 17.0+), Python 3 (read-only upstream asset & golden-vector sync script), XcodeGen (`project.yml`) + gitignored `Config/LocalSigning.xcconfig`.

**Spec:** [2026-12-29-ipad-architecture-design.md](../specs/2026-12-29-ipad-architecture-design.md).

---

## Global Constraints

- **Upstream boundary:** `../openhoyi` is read-only; NEVER commit, branch, or push to `boolean93/openhoyi`.
- **Platform & language floor:** iOS / iPadOS 17.0+ Universal (`TARGETED_DEVICE_FAMILY: "1,2"`, iPad primary desktop console + iPhone full responsive support including **iPhone 18 Pro Max** `440×956pt` portrait / `956×440pt` landscape safe-area & system Dynamic Island avoidance), Swift 6 strict concurrency, SwiftUI + `@Observable`.
- **OpenSpec SDD gate:** Repo enforces `openspec/` (see `AGENTS.md` & `openspec/config.yaml`); every feature/config/architecture change updates `openspec/changes/m1-core-controller/` and passes `openspec validate --all --strict --no-interactive` with 0 errors and 0 warnings before commit/archive.
- **Single-target free self-signing:** 1 App Target only (no App Extensions, no Associated Domains, no Push/CloudKit, no third-party RUM/analytics SDK, no APK self-update, no Classic BT SPP). Personal Team ID & Bundle ID live only in gitignored `Config/LocalSigning.xcconfig`.
- **Hardware safety invariants:**
  - Allowed coffee firmware: `1.1.3 (0x113)`, `1.1.4 (0x114)`, `1.1.5 (0x115)`, `1.1.6 (0x116)`; all others read-only `UNSUPPORTED`.
  - Blocking alarm mask: `0xBFFF` (`C1..C14` + unknown `bit15` block; only `bit14 / C16` is warning).
  - Never treat GATT write callback success as physical execution; never auto-retry unknown writes (except `ExtractionController` stop resend: max 3 retries after 200ms within 2s on fresh `valveOpen`); always re-evaluate `beforeDispatch` at dequeue and pass `OutboundWritePolicy`.
  - Never transmit forbidden command groups (OTA, password change, lever calibration, `0x17`, curve readback, `0x21`).
  - Mock mode MUST use physically isolated `Application Support/mock-sandbox/` and MUST NOT invoke live CoreBluetooth.
- **UI & typography invariants:**
  - Fixed semantic colors (4 curve stages, 4 live metrics, alarm/stop red) NEVER change with brand palette.
  - App font scale (`small 0.9x`, `medium 1.0x`, `large 1.1x`) is independent of iPadOS Dynamic Type; font weights restricted to `300 / 400 / 500 / 550 / 700`.
  - Minimum tap target `>= 48×48pt`; preheat navigation shell maintains `0pt` geometry invariant; critical alerts never use transient Toasts.
  - Home boiler temperature adjustment shows device readback in place with zero extra confirmation banner/toast/layout shift.

## Review Focus

1. **Cross-platform device identity (`AA:BB:CC:DD:EE:FF` vs CoreBluetooth UUID):** Recovery files or Android-migrated records containing uppercase MAC addresses alongside iPad `CBPeripheral.identifier` UUIDs must parse safely, never crash validation, never silently unlock an active `UNKNOWN` recovery block, and never equate a different machine UUID with the original machine → pinned in **Task 4**.
2. **Stale, early, out-of-order, and edge-weight BLE frames:** Early `0x83` frames before `coffeeAuthenticationHandoffAt`, backwards/future/negative-timestamp scale frames, valid cup-removal readings (`-344.00 g`), and out-of-range spikes (`+6001.00 g`, `Int32.min`) must obey `DeviceSession` handoff and `ScaleReadingPolicy` without refreshing stale timestamps or falsely confirming tare → pinned in **Task 3 & Task 4**.
3. **Crash / disconnect mid-write and split two-packet writes:** Dropping BLE or restarting the app while `0x02` start, `0x11` preheat, `0x09` two-packet sleep schedule (packet 1 succeeded, packet 2 blocked/failed), or tare is in flight must write `marker` before `record` with `F_FULLFSYNC`, restore as `UNKNOWN` blocking new controls, refuse auto-resend, and reject clearing with stale `Ownership` tokens → pinned in **Task 4 & Task 5**.
4. **Dequeue-time condition drift & one-way BLE downlink stall:** Mode change (Studio → Cafe), blocking alarm (`bit15`), manual lever opening, or scale expiry occurring while a command sits in `GattQueue` must cancel at `beforeDispatch` with 0 bytes sent; a 7s silent `0x02` start must run exactly 1 read-only `0x01` probe (3s) and at most 1 machine-only reconnect (5s) without touching the scale or resending `0x02` → pinned in **Task 5**.
5. **Mock sandbox isolation & iPad viewport/font resilience:** Toggling Mock mode must disconnect live BLE, route all reads/writes to `mock-sandbox/`, and leave live data untouched; changing app font scale (`0.9x/1.0x/1.1x`) or resizing iPad Split View (`360pt` ↔ `1024pt`) must keep active extraction/drafts intact, preserve `0pt` preheat shell geometry, and keep all controls `>= 48×48pt` without clipping → pinned in **Task 7, Task 9, Task 10**.

---

## File Structure

```text

├── .gitignore
├── README.md
├── Package.swift                                      # SwiftPM workspace (M1-A + M1-B library targets)
├── project.yml                                        # XcodeGen spec for single-target HoyiApp (M1-B)
├── Config/
│   ├── LocalSigning.xcconfig.example                  # Template (committed); LocalSigning.xcconfig gitignored
│   └── Info.plist                                     # BLE, Camera, LocalNetwork, Bonjour, openhoyi://
├── docs/
│   └── superpowers/
│       ├── specs/2026-12-29-ipad-architecture-design.md
│       └── plans/2026-12-29-m1-core-controller.md
├── scripts/
│   └── sync_upstream_assets.py                        # Read-only sync of TSVs, audio, 3519 strings, golden vectors
├── Sources/
│   ├── HoyiProtocol/
│   │   ├── ByteCodec.swift                            # Big-endian / XOR / CRC-16 helpers
│   │   ├── CoffeeModels.swift                         # Settings, IdleTelemetry, ExtractionTelemetry, WeeklySleepSchedule, Alarms
│   │   ├── CoffeeCommands.swift                       # 0x01..0x20 encoders, StoredLeverRecipeFormat, FirmwareProfiles
│   │   ├── CoffeeDecoder.swift                        # decodeLive (0x83, 0x83 0x40/0x80, 0x40, 0x80)
│   │   ├── OutboundWritePolicy.swift                  # Byte-reconstruction whitelist & forbidden group rejection
│   │   ├── CurveShareCodec.swift                      # v1/v2 Base64URL + CRC-16 & FactoryWireProof
│   │   ├── ScaleModels.swift                          # ScaleObservation, ScaleCapabilities, ScaleReadingPolicy
│   │   ├── ScaleAdapters.swift                        # 12 live adapters + 3 offline candidate decoders + stream framers
│   │   └── ScaleAdvertisementClassifier.swift         # MAC-free name/UUID/0xFFFF manufacturer classifier
│   ├── HoyiSession/
│   │   ├── DeviceIdentity.swift                       # Canonical UUID + read-only legacy MAC normalizer
│   │   ├── GattTypes.swift                            # GattTransportDriver protocol, KnownGatt, GattOperation, OperationResult
│   │   ├── GattQueue.swift                            # Single-in-flight queue (cap 64, urgent preempt, no auto-retry)
│   │   ├── GuardedGattDriver.swift                    # Final OutboundWritePolicy wrapper
│   │   ├── DeviceSession.swift                        # 9-state machine, generation, auth handoff, timeouts, freshness
│   │   ├── PersistenceBarrier.swift                   # Two-phase F_FULLFSYNC marker/record barrier + Ownership token
│   │   ├── RecoveryStates.swift                       # ShotRecoveryState, MachineWriteRecoveryState, SplitMachineWriteJournal, Gates
│   │   ├── WriteTrackers.swift                        # Settings, CupReset, SleepNow, SleepSchedule, Readbacks, StandaloneTare
│   │   ├── BrewPreparation.swift                      # Studio 0x11 preheat 8-state machine, PreheatGate, 10m Watchdog
│   │   ├── ExtractionController.swift                 # Start/stop/pre-tare/7s min/1.5s scale guard/3x stop resend/2.8s idle
│   │   ├── PassiveAndLeverControllers.swift           # PassiveShotDetector, PassiveScaleTareController, RightLeverAutoController
│   │   ├── CoffeeDownlinkRecovery.swift               # 5-state 7s silent start -> 0x01 probe -> 1x machine-only reconnect
│   │   ├── ThermalCommandGovernor.swift               # 600ms FirmwareHeaterPiModel + 0.2s RK2 GreyBoxThermalObserver
│   │   ├── SequenceExecutionController.swift          # Multi-stage timeline, 90s rest cap, UNKNOWN abort
│   │   └── MockRuntime.swift                          # Deterministic MockDeviceRuntime + MockExtractionScenario (zero BLE)
│   ├── HoyiDiagnostics/
│   │   ├── CrashSanitizer.swift                       # 6 redaction regexes -> [REDACTED]
│   │   ├── TraceStore.swift                           # Bounded async JSONL (256KiB/8MiB/7d, atomic gzip + verify)
│   │   ├── CrashReportStore.swift                     # Bounded crash JSON (20 files / 512KiB / 64KiB)
│   │   └── DiagnosticsExporter.swift                  # openhoyi-diagnostics-<ms>.zip with decompressed .jsonl
│   ├── HoyiData/
│   │   ├── StorageSandbox.swift                       # Application Support/{live|mock-sandbox} isolation
│   │   ├── FactoryCurveCatalog.swift                  # 100 factory TSV curves + SHA-256 + FactoryWireProof
│   │   ├── ShotHistoryStore.swift                     # 30d / 500 shots + TSV sample sidecars (v1..v4)
│   │   ├── PreferencesStore.swift                     # Typed JSON prefs matching AppBackupPreferencesCodec
│   │   └── CredentialVault.swift                      # Keychain wrapper (coffee password per UUID, no iCloud)
│   ├── HoyiPresentation/                              # Pure Swift UI policies (0 UIKit/SwiftUI; runnable via swift test)
│   │   ├── TaskLayoutMetrics.swift                    # Rail/Bottom/TwoPane/ChartScale breakpoints
│   │   ├── HoyiThemeTokens.swift                      # 3-axis palettes & immutable semantic hex tokens
│   │   ├── HoyiFontPolicy.swift                       # 0.9x/1.0x/1.1x scale & 300/400/500/550/700 weight whitelist
│   │   ├── ExtractionIslandPolicy.swift               # 7-tier Dynamic Island priority & stale "—" formatter
│   │   └── PreheatShellPolicy.swift                   # 2-state 0pt preheat card & holdingReady sleep chain
│   ├── HoyiBluetooth/                                 # CoreBluetooth library (unit tests run on macOS swift test; iOS build needs Xcode)
│   │   ├── CoreBluetoothGattDriver.swift              # CBPeripheral driver, generation guard, maxWriteValueLength
│   │   └── CentralManagerCoordinator.swift            # Single coffee + single scale slots, scan lease, extraction lock
│   └── HoyiApp/                                       # iPadOS single-target SwiftUI App (M1-B, requires Xcode)
│       ├── HoyiAppMain.swift                          # App entry, idleTimerDisabled, URL scheme openhoyi://
│       ├── Theme/                                     # SwiftUI wrappers over HoyiPresentation theme & typography
│       ├── Shell/                                     # AppShellStore, AdaptiveRootShell (Rail/Bottom), Preheat 0pt card
│       ├── Home/                                      # Boiler dial (in-place readback), quick slots, live readings
│       ├── Extraction/                                # 60fps Canvas 4-metric chart, 7-priority Dynamic Island, confirm/stop
│       ├── History/                                   # Basic shot list & detail chart
│       ├── Devices/                                   # Coffee/Scale scan & connect, Machine Settings, Recovery UI
│       └── Resources/                                 # Synced TSVs, audio, Localizable.xcstrings, noto_sans_sc_variable.ttf
└── Tests/
    ├── HoyiProtocolTests/                             # Golden TSV byte-parity + 32,856 frames + 12 scale tests
    ├── HoyiSessionTests/                              # shots.tsv replay + safety gates + barriers + thermal + sequence + mock
    ├── HoyiDiagnosticsTests/                          # JSONL rotation, gzip verify, redaction, ZIP export
    ├── HoyiDataTests/                                 # Sandbox isolation, factory catalog, history TSV, typed prefs
    ├── HoyiPresentationTests/                         # Layout breakpoints, immutable semantic colors, Dynamic Island priority
    └── HoyiBluetoothTests/                            # Advertisement classifier & coordinator gate tests
```

---

## Part M1-A: Pure SwiftPM Hardware Core & Verification (Runnable Now via `swift test`, Zero Xcode Required)

### Task 1: Standalone Private Repo Bootstrap & Read-Only Upstream Asset Sync

**Files:**
- Create: `.gitignore`
- Create: `Package.swift`
- Create: `Config/LocalSigning.xcconfig.example`
- Create: `scripts/sync_upstream_assets.py`
- Create: `docs/superpowers/specs/2026-12-29-ipad-architecture-design.md`
- Create: `docs/superpowers/plans/2026-12-29-m1-core-controller.md`
- Test: `scripts/test_sync_upstream_assets.py`

**Interfaces:**
- Consumes: Read-only upstream files under `../openhoyi` (`protocol-core/src/test/resources/*.tsv`, `device-session/src/test/resources/shots.tsv`, `mobile/src/main/assets/factory_*.tsv`, `mobile/src/main/assets/brew-feedback/*`, `mobile/src/main/res/font/noto_sans_sc_variable.ttf`, `mobile/src/main/assets/licenses/NotoSansSC-OFL.txt`, `mobile/src/main/res/values*/*.xml`).
- Produces:
  - Clean git repository `<repo-root>` on branch `main` with **no** upstream git remote pointing to `boolean93/openhoyi`.
  - `Package.swift` declaring Swift 6 targets `HoyiProtocol`, `HoyiSession`, `HoyiDiagnostics`, `HoyiData`, `HoyiPresentation`, and `HoyiBluetooth` plus matching test targets.
  - `scripts/sync_upstream_assets.py --upstream <path> --out <path>` exporting:
    - Golden test vectors into `Tests/HoyiProtocolTests/Fixtures/` and `Tests/HoyiSessionTests/Fixtures/`
    - Factory curves, 14 brew-feedback audio files, and `noto_sans_sc_variable.ttf` + `NotoSansSC-OFL.txt` into `Sources/HoyiApp/Resources/` (and factory TSVs into `Sources/HoyiData/Resources/`)
    - Merged `Localizable.xcstrings` from `values/*.xml` (3,519 zh-Hans keys) + `values-en/*.xml` (3,518 en keys), converting `%N$s` → `%N$@`, verifying placeholder multiset & `\n` parity, rejecting BiDi/control chars.

- [ ] **Step 1: Initialize `<repo-root>` and write failing sync script test**

Create repo directory (outside `../openhoyi`), run `git init -b main`, add `.gitignore` (ignoring `.build/`, `.swiftpm/`, `Config/LocalSigning.xcconfig`, `*.xcuserdata`, `.DS_Store`), copy spec and plan into `docs/superpowers/`. Write `scripts/test_sync_upstream_assets.py` using `unittest`:
```python
def test_convert_placeholders_and_reject_bidi():
    assert convert_android_format("已选 %1$s（%2$d 克）%%") == "已选 %1$@（%2$d 克）%%"
    assert validate_placeholder_parity("%1$@ %2$d", "%2$d %1$@") is True
    assert validate_placeholder_parity("%1$@ %2$d", "%1$@") is False
    assert contains_forbidden_chars("safe\u202Etext") is True

def test_sync_from_upstream_produces_expected_counts(tmp_path):
    summary = sync_all(Path("../openhoyi"), tmp_path)
    assert summary["zh_keys"] >= 3500
    assert summary["en_keys"] >= 3500
    assert summary["audio_files"] == 14
    assert summary["golden_files"] >= 10
    assert (tmp_path / "Sources/HoyiApp/Resources/Localizable.xcstrings").is_file()
```

- [ ] **Step 2: Run sync test to verify it fails**

Run: `python3 -m unittest discover -s scripts -p 'test_*.py' -v`
Expected: FAIL with `ModuleNotFoundError: No module named 'sync_upstream_assets'`.

- [ ] **Step 3: Implement `scripts/sync_upstream_assets.py`, `Package.swift`, and `Config/LocalSigning.xcconfig.example`**

Implement `sync_upstream_assets.py` (CLI + importable functions `convert_android_format`, `validate_placeholder_parity`, `contains_forbidden_chars`, `sync_all`) parsing all `<string name="...">` entries across `values/*.xml` and `values-en/*.xml` (handling Android XML escapes `\'`, `\"`, `\n`, `\uXXXX`), generating Xcode String Catalog JSON (`version: "1.0"`, `sourceLanguage: "zh-Hans"`), and copying exact TSV golden vectors & audio files with SHA-256 manifest. Create `Package.swift` (swift-tools-version: 6.0, platforms `.macOS(.v14), .iOS(.v17)`) with stub target files so `swift package resolve` succeeds.

- [ ] **Step 4: Run sync script, unit test, and verify clean git remote boundary**

Run:
```bash
cd <repo-root> && \
python3 -m unittest discover -s scripts -p 'test_*.py' -v && \
python3 scripts/sync_upstream_assets.py --upstream ../openhoyi --out . && \
swift build && \
git remote -v && \
git -C ../openhoyi status --short
```
Expected: Python tests PASS, asset sync writes `Localizable.xcstrings` + all fixtures, `swift build` succeeds, `git remote -v` is empty, and upstream `../openhoyi` status is completely clean.

- [ ] **Step 5: Commit**

```bash
cd <repo-root> && \
git add . && \
git commit -m "chore: bootstrap standalone openhoyi-ipad repo and upstream asset sync"
```

---

### Task 2: `HoyiProtocol` — HOYI Coffee Machine Codecs, Alarms, Whitelist & Curve Share

**Files:**
- Create: `Sources/HoyiProtocol/ByteCodec.swift`
- Create: `Sources/HoyiProtocol/CoffeeModels.swift`
- Create: `Sources/HoyiProtocol/CoffeeCommands.swift`
- Create: `Sources/HoyiProtocol/CoffeeDecoder.swift`
- Create: `Sources/HoyiProtocol/OutboundWritePolicy.swift`
- Create: `Sources/HoyiProtocol/CurveShareCodec.swift`
- Test: `Tests/HoyiProtocolTests/CoffeeProtocolGoldenTests.swift`

**Interfaces:**
- Consumes: Synced golden fixtures in `Tests/HoyiProtocolTests/Fixtures/` (`golden.tsv`, `notifications.tsv`, `brew_wait_wire.tsv`, `cup_reset_wire.tsv`, `machine_settings_wire.tsv`, `sleep_schedule_wire.tsv`, `factory_curves_v3.tsv`, `factory_wire_v1.tsv`, `factory_slot_wire_v1.tsv`).
- Produces:
  - `public struct ByteFrame: Equatable, Hashable, Sendable { public let bytes: [UInt8]; public var hex: String }`
  - `public struct WallClockDateTime: Equatable, Sendable { public let year, month, day, hour, minute, second: Int }` (replaces `java.time.LocalDateTime`)
  - `public struct CoffeeFirmware: Equatable, Hashable, Sendable { public let major, minor, patch: Int; public var integerVersion: Int; public var isControlSupported: Bool; public var supportsFilterFlag: Bool }`
  - `public enum HoyiMessage: Equatable, Sendable { case settings(CoffeeSettings); case sleepPart(SleepPart); case idle(IdleTelemetry); case extraction(ExtractionTelemetry) }`
  - `public enum DecodeResult<T: Equatable & Sendable>: Equatable, Sendable { case valid(T); case unknown(ByteFrame); case invalid(String, ByteFrame) }`
  - `public enum HoyiCodec { public static func decodeLive(_ bytes: [UInt8]) -> DecodeResult<HoyiMessage> }`
  - `public enum CoffeeAlarmPolicy { public static let blockingMask: UInt16 = 0xBFFF; public static func firstBlockingAlarm(for bits: UInt16) -> CoffeeAlarm?; public static func isBlocking(_ bits: UInt16) -> Bool }`
  - `public struct EncodedCommand: Equatable, Sendable { public let frame: ByteFrame; public let sensitive: Bool }`
  - `public enum CoffeeCommands` (exact methods: `authenticate(at:password:)`, `start(_:)`, `stop(slot:)`, `setting(_:)`, `brewWait(celsius:)`, `sleepSchedule(_:)`, `cupReset()`, `sleepNow()`, `storedLeverRecipe(_:)`)
  - `public enum OutboundWritePolicy { public static func authorizeCoffeeWrite(_ frame: ByteFrame) -> WriteAuthorization }`
  - `public enum CurveShareCodec` (`encodeSingle`/`decodeSingle`, `encodeSequence`/`decodeSequence`, CRC-16/CCITT-FALSE) & `public enum FactoryWireProof`

- [ ] **Step 1: Write failing golden byte-parity tests in `Tests/HoyiProtocolTests/CoffeeProtocolGoldenTests.swift`**

Write `@Test` suites covering:
- `goldenTsvMatchesByteForByte`: all rows in `golden.tsv` decode to exact expected fields.
- `replay32856RealMachineNotifications`: all 32,856 frames in `notifications.tsv` decode with zero unexpected invalid/crash results and exact counts matching upstream `ProtocolChecks.kt`.
- `brewWaitWireParity`: all 32 rows in `brew_wait_wire.tsv` (`0`, `75..105`) match `CoffeeCommands.brewWait` hex byte-for-byte; invalid values (`1`, `74`, `106`, `-1`) throw.
- `cupResetAndSettingsWireParity`: `cup_reset_wire.tsv` (1 row) + `machine_settings_wire.tsv` (593 rows) + `sleep_schedule_wire.tsv` (Monday-first 19B + 15B write pairs) match byte-for-byte.
- `factoryWireAndSlotWireParity`: all 100 rows in `factory_wire_v1.tsv` + all 500 rows in `factory_slot_wire_v1.tsv` match `CoffeeCommands.start` and pass `FactoryWireProof`.
- `all65536AlarmCombinations`: exhaustive `UInt16(0)...UInt16.max` loop proving only `0x0000` and `0x4000 (C16)` are non-blocking, while `bit0..13` and unknown `bit15 (0x8000)` block.
- `outboundWritePolicyRejectsForbiddenGroups`: `0x17`, `0x21`, malformed length, bad XOR, out-of-range `0x04` temperature (`74`/`106`), invalid stop slot (`0`/`6`/`8`) are rejected; `0x01` auth marks `sensitive = true`.
- `curveShareRoundtripAndCrcRejection`: v1 single curve & v2 sequence roundtrip; 1-bit flip fails CRC-16.

- [ ] **Step 2: Run tests to verify failure**

Run: `cd <repo-root> && swift test --filter CoffeeProtocolGoldenTests`
Expected: FAIL (types/methods not defined).

- [ ] **Step 3: Implement `ByteCodec.swift`, `CoffeeModels.swift`, `CoffeeCommands.swift`, `CoffeeDecoder.swift`, `OutboundWritePolicy.swift`, `CurveShareCodec.swift`**

Port exact frame layouts, big-endian integer units, XOR rules (`0x83`/`0x40`/long commands XOR=0; `0x80` no XOR; 5B short commands trailing `0x00`, `0x20` trailing `0x21`), firmware whitelist (`0x113..0x116`), Sunday-first `0x83 0x40/0x80` readback vs Monday-first `0x09` write, and `StoredLeverRecipeFormat` (`0x08`) directly from read-only upstream `protocol-core/src/main/kotlin/io/openhoyi/protocol/` and `mobile/.../CurveShareCodec.kt`.

- [ ] **Step 4: Run tests to verify 100% byte-parity pass**

Run: `cd <repo-root> && swift test --filter CoffeeProtocolGoldenTests`
Expected: PASS (0 byte diffs across 32,856 notifications + 1,793+ command encodings + 65,536 alarm masks).

- [ ] **Step 5: Commit**

```bash
cd <repo-root> && \
git add Sources/HoyiProtocol Tests/HoyiProtocolTests && \
git commit -m "feat(protocol): implement HOYI coffee codecs, whitelist, alarms, and curve share with golden parity"
```

---

### Task 3: `HoyiProtocol` — All 12 Live Bluetooth Scale Adapters, 3 Offline Decoders & Reading Policy

**Files:**
- Create: `Sources/HoyiProtocol/ScaleModels.swift`
- Create: `Sources/HoyiProtocol/ScaleAdapters.swift`
- Create: `Sources/HoyiProtocol/ScaleAdvertisementClassifier.swift`
- Test: `Tests/HoyiProtocolTests/ScaleProtocolTests.swift`

**Interfaces:**
- Consumes: `ByteFrame`, `DecodeResult` from Task 2.
- Produces:
  - `public enum ScaleEvidence: Equatable, Sendable { case verifiedTransport, documentedTransport, liveReadOnly, offlineCandidate }`
  - `public struct ScaleCapabilities: Equatable, Sendable { public let weight, tare, deviceFlow, battery, validatedWeightControl, protocolSupportedWeightControl, automaticTare, softwareTare, requiresUnitReadback, requiresTareAck, readOnlyTransport: Bool; public var eligibleForTargetWeight: Bool }`
  - `public struct ScaleObservation: Equatable, Sendable { public let hundredthsGram: Int; public let hundredthsGramPerSecond: Int?; public let batteryPercent: Int?; public let unitVerified: Bool; public let raw: ByteFrame }`
  - `public enum ScaleReadingPolicy { public static let minHundredthsGram = -50_000; public static let maxHundredthsGram = 600_000; public static let freshnessMs: Int64 = 1_500; public static let nearZeroHundredthsGram = 50; public static func isValidWeight(_ hundredthsGram: Int) -> Bool; public static func isNearZero(_ hundredthsGram: Int) -> Bool; public static func isFresh(readingAtMs: Int64, nowMs: Int64, previousAtMs: Int64?) -> Bool }`
  - `public struct ScaleGattBinding: Equatable, Sendable { public let serviceUUID: String; public let writeUUID: String?; public let notifyUUID: String; public let writeMode: ScaleWriteMode; public let preferredMtu: Int?; public let subscribeTimeoutMs: Int64 }`
  - `public protocol ScaleProtocolAdapter: Sendable` + registry `ScaleAdapterRegistry.allLive` (all 12 exact IDs: `bookoo`, `bookoo-ultra-legacy`, `felicita-ascii-legacy`, `timemore-dot`, `timemore-basic-link`, `timemore-esp`, `acaia-a-legacy`, `acaia-ap-legacy`, `difluid-ee-legacy`, `difluid-dd-legacy`, `felicita-ascii-read-only`, `timemore-legacy-read-only`) + 3 offline candidate decoders (`acaia`, `felicita`, `difluid`).
  - `public enum ScaleAdvertisementClassifier { public static func protocolId(name: String, serviceUUIDs: [String], timemoreManufacturerData: [UInt8]?) -> String?; public static func discoveryName(...) -> String; public static func diagnosticSummary(...) -> String? }`

- [ ] **Step 1: Write failing tests in `Tests/HoyiProtocolTests/ScaleProtocolTests.swift`**

Write `@Test` cases pinning:
- `bookooVectorDecoding`: `030B000000012D007A3A2D03424600C803010084` → `-312.90 g`, `-8.34 g/s`, `battery = 70%`; invalid sign byte rejected; init schedule is exactly 3 frames (`500/1000/2000ms`), never sending `03 0A 07`.
- `felicitaStreamAndBatteryHysteresis`: 18B ASCII frame + split stream assembly, `oz` frames dropped, battery `129..158` 10% quantized with 1-LSB hysteresis, out-of-range battery clears battery without breaking weight; read-only adapter enforces `writeUUID == nil` and `softwareTare == true`.
- `timemoreDotBasicEspAndLegacy`: `A5 5A` CRC-16/IBM stream assembly, `timemore-dot`/`timemore-basic-link` require `0x06` gram confirmation before trusting weight, `timemore-esp` trusts grams by default with 2-byte zero tare payload and 35s subscribe timeout; `0xFFFF` manufacturer data `[0x01, 0x01/0x02/0x03]` + `FFF0` resolves renamed scales; `timemore-legacy-read-only` parses 9B `0x10` frames with `battery == nil`.
- `acaiaAndDiFluidDynamicBindingAndUnitTrust`: Acaia A (`unit=0|2` gram trust, `1|5` revoke, 4500ms heartbeat, `0x08` status `b[4] & 0x7F` battery `0x60 -> 96%`), Acaia AP (Pyxis 6B tare, `49535343`), DiFluid EE/DD (`DF DF` checksum, 13B self-contained vs 12B requiring prior gram readback, `03 05` battery).
- **Review Focus #2 pinning (`scaleReadingPolicyEdgeCases`)**: `-34400` (`-344.00g`) is VALID; `-50001`, `+600001`, `Int.min` are INVALID and `isNearZero(Int.min) == false` (no abs overflow); negative/future/backwards timestamps (`readingAtMs < 0`, `readingAtMs > nowMs`, `readingAtMs < previousAtMs`, `nowMs - readingAtMs > 1500`) return `false`.
- `offlineDecodersNeverEligibleForControl`: all 3 offline decoders have `evidence == .offlineCandidate` and `capabilities.eligibleForTargetWeight == false`.

- [ ] **Step 2: Run tests to verify failure**

Run: `cd <repo-root> && swift test --filter ScaleProtocolTests`
Expected: FAIL.

- [ ] **Step 3: Implement `ScaleModels.swift`, `ScaleAdapters.swift`, and `ScaleAdvertisementClassifier.swift`**

Port exact frame formats, stateful stream reassemblers, CRC/checksums, unit-trust revocation, Acaia/DiFluid GATT endpoint selectors, and `ScaleAdvertisementClassifier` directly from upstream `protocol-core`, `device-session/*ScaleProtocolAdapter.kt`, and `bluetooth-android/ScaleAdvertisementClassifier.kt`.

- [ ] **Step 4: Run tests to verify pass**

Run: `cd <repo-root> && swift test --filter ScaleProtocolTests`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
cd <repo-root> && \
git add Sources/HoyiProtocol Tests/HoyiProtocolTests && \
git commit -m "feat(protocol): add 12 live scale adapters, 3 offline decoders, classifier, and reading policy"
```

---

### Task 4: `HoyiSession` — `DeviceIdentity`, `GattQueue`, `DeviceSession` & Two-Phase Persistence Barriers

**Files:**
- Create: `Sources/HoyiSession/DeviceIdentity.swift`
- Create: `Sources/HoyiSession/GattTypes.swift`
- Create: `Sources/HoyiSession/GattQueue.swift`
- Create: `Sources/HoyiSession/GuardedGattDriver.swift`
- Create: `Sources/HoyiSession/DeviceSession.swift`
- Create: `Sources/HoyiSession/PersistenceBarrier.swift`
- Create: `Sources/HoyiSession/RecoveryStates.swift`
- Test: `Tests/HoyiSessionTests/DeviceSessionAndBarrierTests.swift`

**Interfaces:**
- Consumes: `HoyiProtocol` (`ByteFrame`, `HoyiCodec`, `CoffeeCommands`, `OutboundWritePolicy`, `ScaleProtocolAdapter`, `ScaleReadingPolicy`, `WallClockDateTime`).
- Produces:
  - `public struct DeviceIdentity: Equatable, Hashable, Codable, Sendable` (`init?(parsing: String)` accepting canonical uppercase UUID or legacy uppercase MAC `XX:XX:XX:XX:XX:XX`; `var isLegacyMac: Bool`; `var canonical: String`)
  - `public protocol GattTransportDriver: Sendable` (connect, discover, requestMtu, subscribe, write, disconnect, close; callback delivery tagged by `generation: UInt64`)
  - `public actor GattQueue` (`enqueue(priority: .normal | .urgent, beforeDispatch: @Sendable () -> Bool, ...)`, cap 64, single in-flight, urgent evicts tail, never auto-retries write, returns `.rejectedBeforeDispatch` / `.succeeded` / `.failed` / `.unknown`)
  - `public final class GuardedGattDriver: GattTransportDriver` (enforces `OutboundWritePolicy.authorizeCoffeeWrite` before every coffee write)
  - `public actor DeviceSession` (9 states `.disconnected .. .ready/.unsupported/.failed`, timeouts Connect 22s / Discover 10s / Subscribe 5s [35s Timemore] / Auth 10s / Sync 10s, `coffeeAuthenticationHandoffAt`, `BrewSettingsEvidence`, `SettingsFreshness` 180s, `SleepScheduleFreshness` 180s + 10s pair gap)
  - `public final class RecoveryPersistenceBarrier<Record: Codable & Equatable & Sendable>: Sendable` (atomic temp write + `fcntl(F_FULLFSYNC)`, writes marker before record, clears marker only after non-pending record succeeds, reads marker first)
  - `public struct RecoveryOwnership: Equatable, Hashable, Sendable` + `ShotRecoveryState`, `MachineWriteRecoveryState`, `ShotRecoveryGate`, `SplitMachineWriteJournal`

- [ ] **Step 1: Write failing tests in `Tests/HoyiSessionTests/DeviceSessionAndBarrierTests.swift`**

Write `@Test` cases pinning:
- **Review Focus #1 (`deviceIdentityUuidAndLegacyMacHandling`)**: valid UUID normalizes uppercase; legacy Android MAC (`AA:BB:CC:DD:EE:FF`) parses with `isLegacyMac == true`; malformed strings rejected; `ShotRecoveryState` armed with iPad UUID refuses clear from a different UUID or legacy MAC; corrupted JSON marker restores `UNKNOWN` and stays locked.
- **Review Focus #2 (`earlyAuthNotificationIgnoredAndGenerationIsolation`)**: `0x83` arriving *before* auth write callback does NOT transition `DeviceSession` to `.ready`; `0x83` arriving *after* auth write callback transitions to `.ready`; firmware `1.1.2` transitions to `.unsupported`; stale callback from `generation - 1` is silently dropped.
- `gattQueueSingleInFlightUrgentAndBeforeDispatch`: queue cap 64; urgent stop preempts normal queue; `beforeDispatch == false` at dequeue sends 0 bytes and returns `.rejectedBeforeDispatch`; disconnect while in-flight yields `.unknown` and never auto-retries.
- **Review Focus #3 (`twoPhasePersistenceBarrierCrashAndOwnership`)**: simulated failure after marker write leaves marker intact so fresh restart restores pending `UNKNOWN`; simulated record clear failure retains marker; re-arming same address increments revision and rejects old `RecoveryOwnership` token on clear.
- `sleepScheduleDoubleReadbackFreshness`: new `0x40` first-part invalidates old `0x80` tail; gap `> 10s` or age `> 180s` rejects completeness.

- [ ] **Step 2: Run tests to verify failure**

Run: `cd <repo-root> && swift test --filter DeviceSessionAndBarrierTests`
Expected: FAIL.

- [ ] **Step 3: Implement `DeviceIdentity.swift`, `GattTypes.swift`, `GattQueue.swift`, `GuardedGattDriver.swift`, `DeviceSession.swift`, `PersistenceBarrier.swift`, `RecoveryStates.swift`**

Use POSIX `open`/`write`/`fcntl(fd, F_FULLFSYNC)`/`rename` + parent dir `fsync` for `RecoveryPersistenceBarrier` and `TarePersistenceBarrier` so durability matches Android's `fd.sync()` contract. Ensure deterministic injectable monotonic clock (`@Sendable () -> Int64`).

- [ ] **Step 4: Run tests to verify pass**

Run: `cd <repo-root> && swift test --filter DeviceSessionAndBarrierTests`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
cd <repo-root> && \
git add Sources/HoyiSession Tests/HoyiSessionTests && \
git commit -m "feat(session): add DeviceIdentity, GattQueue, DeviceSession, and two-phase recovery barriers"
```

---

### Task 5: `HoyiSession` — Extraction, Preheat, Passive/Lever, Downlink Self-Recovery & Write Trackers

**Files:**
- Create: `Sources/HoyiSession/WriteTrackers.swift`
- Create: `Sources/HoyiSession/BrewPreparation.swift`
- Create: `Sources/HoyiSession/ExtractionController.swift`
- Create: `Sources/HoyiSession/PassiveAndLeverControllers.swift`
- Create: `Sources/HoyiSession/CoffeeDownlinkRecovery.swift`
- Test: `Tests/HoyiSessionTests/ExtractionAndSafetyGateTests.swift`

**Interfaces:**
- Consumes: Task 4 (`DeviceSession`, `GattQueue`, `RecoveryStates`, `RecoveryPersistenceBarrier`, `DeviceIdentity`) + Task 2/3 (`HoyiProtocol`).
- Produces:
  - `SettingsWriteTracker`, `CupResetTracker` (dual watermark sequence numbers), `SleepNowTracker`, `SleepScheduleWriteTracker`, `OrdinaryWriteReadback`, `CupResetReadback`, `StandaloneTare`, `DeviceConnectionGate`
  - `BrewPreparation` (8-state), `PreheatGate`, `BrewPreparationWatchdog` (600,000ms)
  - `ExtractionStartGate` (all 12 blocking reasons), `ExtractionController` (`IDLE/STARTING/RUNNING/STOP_REQUESTED/ENDED_OBSERVED/OUTCOME_UNKNOWN`), `CoffeeStartContext` (5s expiry)
  - `PassiveShotDetector` (2 consecutive advancing valveOpen frames, `>=12s` commit, `>2.8s` idle end), `PassiveScaleTareController` (6s `>=30g` + `300ms ±1g` cup placement), `RightLeverAutoController`
  - `CoffeeDownlinkRecovery` (5-state: `HEALTHY`, `START_UNRESPONSIVE`, `PROBING`, `AUTO_RECONNECTING`, `CONTROL_UNRESPONSIVE`)

- [ ] **Step 1: Write failing safety & replay tests in `Tests/HoyiSessionTests/ExtractionAndSafetyGateTests.swift`**

Write `@Test` cases pinning:
- `shotsTsvRealReplayParity`: replay `Tests/HoyiSessionTests/Fixtures/shots.tsv` (2,428 rows) verifying pre-tare sequence rejection on cup 3's out-of-order start and target-weight stop trigger parity.
- **Review Focus #3 (`splitSleepSchedulePacketTwoBlockedStaysUnknown`)**: packet 1 succeeds, packet 2 blocked by state drift → result is `UNKNOWN`, recovery record stays armed, no rollback and no auto-retry.
- **Review Focus #4 (`dequeueDriftCancelsStartPreheatAndTareWithoutSending`)**: Studio→Cafe flip, `bit15` alarm, manual valveOpen, or scale staleness while queued cancels via `beforeDispatch` with 0 GATT writes emitted.
- **Review Focus #4 (`downlinkStallProbesOnceAndReconnectsCoffeeOnly`)**: `0x02` sent → 7s no `0x80` → enters `START_UNRESPONSIVE` → runs exactly 1 read-only `0x01` probe (3s timeout) → at most 1 coffee-only reconnect (5s sync, scale untouched, `0x02` NOT resent) → fails into `CONTROL_UNRESPONSIVE` while still allowing passive shot recording.
- `targetWeightStopAndThreeStopResends`: respects 7s `minimumBrewMs`; read-only scale locks software tare baseline without BLE writes; scale drop >1.5s triggers `SCALE_UNAVAILABLE` stop; `valveOpen` after `STOP_REQUESTED` resends `stop(explicitSlot)` after 200ms up to 3 times within 2s; continuous idle `>2800ms` enters `ENDED_OBSERVED`.
- `passiveShot12sPurgeFilterAndCupPlacementTare`: `<12s` flush never commits to history; `>=12s` commits; `>=30g` cup drop within 6s stabilizing `300ms` issues at most 1 extra tare.
- `cupResetDualWatermarkAndPreheatTimeoutOwnership`: stale older zero cup count never clears newer non-zero count; re-armed preheat rejects expired watchdog timer's old ownership.

- [ ] **Step 2: Run tests to verify failure**

Run: `cd <repo-root> && swift test --filter ExtractionAndSafetyGateTests`
Expected: FAIL.

- [ ] **Step 3: Implement `WriteTrackers.swift`, `BrewPreparation.swift`, `ExtractionController.swift`, `PassiveAndLeverControllers.swift`, `CoffeeDownlinkRecovery.swift`**

Port exact state transitions, timings, and invariants from upstream `device-session/src/main/kotlin/io/openhoyi/session/` (referencing `docs/protocol-safety-gates.md` and `docs/architecture.md`).

- [ ] **Step 4: Run tests to verify pass**

Run: `cd <repo-root> && swift test --filter ExtractionAndSafetyGateTests`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
cd <repo-root> && \
git add Sources/HoyiSession Tests/HoyiSessionTests && \
git commit -m "feat(session): implement extraction, preheat, passive/lever, downlink recovery, and write trackers"
```

---

### Task 6: `HoyiSession` — Thermal Feedforward Governor, Sequence Controller & Deterministic Mock Runtime

**Files:**
- Create: `Sources/HoyiSession/ThermalCommandGovernor.swift`
- Create: `Sources/HoyiSession/SequenceExecutionController.swift`
- Create: `Sources/HoyiSession/MockRuntime.swift`
- Test: `Tests/HoyiSessionTests/ThermalSequenceAndMockTests.swift`

**Interfaces:**
- Consumes: Tasks 2–5 (`HoyiProtocol`, `ExtractionController`, `BrewPreparation`, `DeviceSession`).
- Produces:
  - `public final class FirmwareHeaterPiModel` (`PI_PERIOD_SEC = 0.6`, exact brewing/idle piecewise PI + `flow > 2.5 && T < T_set` 100% override)
  - `public final class GreyBoxThermalObserver` (0.2s RK2 2-node `[tCore, tNtc]` Kalman thermal observer with 25-step heat / 22-step flow transport FIFO, porting exact fitted constants from read-only upstream `mobile/.../ThermalCommandGovernor.kt`)
  - `public final class ThermalCommandGovernor` (inter-pour boost cap `96°C`, 0%-PWM active braking, 1.2s early reset)
  - `public actor SequenceExecutionController` (`POURING/RESTING/STOPPING/ABORTED_IDLE/ENDED_OBSERVED/OUTCOME_UNKNOWN`, single-cup timeline, pre-tare only before first pour, 90s rest cap, `[-2.0°C, +1.5°C]` feedforward window, immediate abort of remaining pours on any `UNKNOWN`/disconnect)
  - `public actor MockDeviceRuntime` & `public actor MockExtractionScenario` (zero CoreBluetooth dependency; 5s linear preheat, 5-phase single-curve simulation, multi-stage sequence simulation, scale weight/flow/tare/battery injection, deterministic fault/unknown injection)

- [ ] **Step 1: Write failing tests in `Tests/HoyiSessionTests/ThermalSequenceAndMockTests.swift`**

Write `@Test` cases pinning:
- `firmwarePiModelMatchesPiecewiseRegimes`: verifies all 5 idle error bands (`<=-0.1`, `(-0.1,1.0)`, `[1.0,1.5)`, `[1.5,10.0)`, `>=10.0`) and brewing high-flow 100% override at 0.6s steps.
- `greyBoxObserverTracksHeatAndFlowDelay`: feeding known step heat/flow inputs updates `[tCore, tNtc]` after exact 25/22 sub-step transport delays without NaN/divergence; governor clamps boost `<= 96°C`.
- `sequenceControllerSingleTimelineAndUnknownAbort`: 3-pour auto-pour executes as 1 cup with tare only on pour 1; injecting `UNKNOWN` or disconnect on pour 2 immediately halts pour 3.
- `mockRuntimeCompletesFullBrewAndFaultInjection`: 5s preheat reaches target, single-curve mock shot traverses all 5 stages and reaches `ENDED_OBSERVED`; `MockExtractionScenario` triggers `OUTCOME_UNKNOWN` recovery gate deterministically.

- [ ] **Step 2: Run tests to verify failure**

Run: `cd <repo-root> && swift test --filter ThermalSequenceAndMockTests`
Expected: FAIL.

- [ ] **Step 3: Implement `ThermalCommandGovernor.swift`, `SequenceExecutionController.swift`, and `MockRuntime.swift`**

Port exact ODE constants and Kalman gains from upstream `mobile/src/main/kotlin/io/openhoyi/mobile/ThermalCommandGovernor.kt`, sequence rules from `SequenceExecutionController.kt`, and mock behaviors from `MockDeviceRuntime.kt` / `MockExtractionScenario.kt`.

- [ ] **Step 4: Run tests to verify pass**

Run: `cd <repo-root> && swift test --filter ThermalSequenceAndMockTests`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
cd <repo-root> && \
git add Sources/HoyiSession Tests/HoyiSessionTests && \
git commit -m "feat(session): add thermal feedforward governor, sequence controller, and mock runtime"
```

---

### Task 7: `HoyiDiagnostics` & `HoyiData` (M1 Foundation: Isolated Sandboxes, Factory Curves, Basic History, Keychain)

**Files:**
- Create: `Sources/HoyiDiagnostics/CrashSanitizer.swift`
- Create: `Sources/HoyiDiagnostics/TraceStore.swift`
- Create: `Sources/HoyiDiagnostics/CrashReportStore.swift`
- Create: `Sources/HoyiDiagnostics/DiagnosticsExporter.swift`
- Create: `Sources/HoyiData/StorageSandbox.swift`
- Create: `Sources/HoyiData/FactoryCurveCatalog.swift`
- Create: `Sources/HoyiData/ShotHistoryStore.swift`
- Create: `Sources/HoyiData/PreferencesStore.swift`
- Create: `Sources/HoyiData/CredentialVault.swift`
- Test: `Tests/HoyiDiagnosticsTests/DiagnosticsTests.swift`
- Test: `Tests/HoyiDataTests/HoyiDataM1Tests.swift`

**Interfaces:**
- Consumes: `HoyiProtocol` (`FactoryWireProof`, `CoffeeCommands`), `HoyiSession` (`DeviceIdentity`).
- Produces:
  - `public enum CrashSanitizer { public static func redact(_ text: String) -> String }` (6 regex rules: `Authorization`, `Bearer/Basic`, URL basic auth, `sk-/AIza/gh*/xox*`, JSON/KV secrets → `[REDACTED]`)
  - `public actor TraceStore` (JSONL, bounded 512 queue dropping silently with `dropped` counter, 256 KiB segment, 8 MiB total, 7-day retention pinned to segment creation mtime, atomic gzip + byte-for-byte decompress verify)
  - `public actor CrashReportStore` (20 files / 512 KiB total / 64 KiB single report)
  - `public enum DiagnosticsExporter { public static func exportZip(traceStore:crashStore:exitReasons:to:) async throws -> URL }` (`metadata.json` + decompressed `trace-*.jsonl` + `crashes/*.json` + `exit-reasons.json`)
  - `public enum AppRuntimeMode: String, Sendable { case live, mock }` + `public struct StorageSandbox: Sendable` (strictly separates `Application Support/live/` vs `Application Support/mock-sandbox/`)
  - `public struct FactoryCurveCatalog: Sendable` (loads all 100 TSV curves + wire proofs, SHA-256 verified)
  - `public actor ShotHistoryStore` (max 500 shots / 30d window, atomic TSV `samples-<id>.tsv` + sidecar SHA-256 binding, non-terminal shots downgraded to `UNKNOWN` on cold restart)
  - `public actor PreferencesStore` (typed JSON files matching Android `AppBackupPreferencesCodec`: `STRING/INT/LONG/FLOAT/BOOLEAN/STRING_SET` for appearance 3-axis, font size `small/medium/large`, language `zh-Hans/en`, navigation visibility, presets, curves, shot_history)
  - `public protocol CredentialVault: Sendable` + `KeychainCredentialVault` (`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`, zero iCloud sync) + `InMemoryCredentialVault` (for unit tests & mock sandbox)

- [ ] **Step 1: Write failing tests in `Tests/HoyiDiagnosticsTests/DiagnosticsTests.swift` and `Tests/HoyiDataTests/HoyiDataM1Tests.swift`**

Write `@Test` cases pinning:
- `crashSanitizerRedactsAllSixSecretClasses`: API keys (`sk-...`), Bearer tokens, Basic URL creds, JSON `"password"`/`"apiKey"` all become `[REDACTED]`.
- `traceStoreRotationGzipVerifyAndZipExport`: writing >256 KiB rotates to `.jsonl.gz`, verified decompression matches, exporting ZIP yields plain uncompressed `trace-*.jsonl` + valid `metadata.json`.
- **Review Focus #5 (`sandboxLiveAndMockCompleteIsolation`)**: writing shots/prefs/credentials in `.mock` sandbox leaves `.live` directory completely untouched (0 files created or modified in `live/`).
- `factoryCatalogLoadsAll100CurvesAndVerifiesWireProof`: all 100 curves (`dark/medium/light/super` × 25) load and pass `FactoryWireProof`.
- `shotHistoryColdRestartDowngradesUnsettledToUnknown`: persisting a `RUNNING` shot and re-opening `ShotHistoryStore` marks it `UNKNOWN`; sample TSV roundtrip preserves exact 6–9 columns.
- `preferencesTypedJsonMatchesBackupCodec`: roundtrips `appearance` (dark + 4 palettes + studio/classic), `app_typography` (`small/medium/large`, unknown falls back to `medium`), and `navigation_visibility` (only `beans`/`scale` hideable; core 4 always visible).

- [ ] **Step 2: Run tests to verify failure**

Run: `cd <repo-root> && swift test --filter 'DiagnosticsTests|HoyiDataM1Tests'`
Expected: FAIL.

- [ ] **Step 3: Implement `HoyiDiagnostics` and `HoyiData` M1 files**

Use `zlib` (`#if canImport(zlib)` / Darwin `libz`) for gzip + ZIP CRC32/Deflate (pure stdlib + system `libz`, zero external SwiftPM dependencies). Implement strict file permissions and atomic temp-file swaps.

- [ ] **Step 4: Run full M1-A test suite (`swift test`)**

Run: `cd <repo-root> && swift test`
Expected: ALL M1-A tests PASS across `HoyiProtocolTests`, `HoyiSessionTests`, `HoyiDiagnosticsTests`, and `HoyiDataTests` (zero warnings, zero failures — **M1-A checkpoint complete on macOS CLI without Xcode**).

- [ ] **Step 5: Commit**

```bash
cd <repo-root> && \
git add Sources/HoyiDiagnostics Sources/HoyiData Tests/HoyiDiagnosticsTests Tests/HoyiDataTests && \
git commit -m "feat(data,diagnostics): add bounded JSONL/crash/ZIP diagnostics and isolated M1 storage layer"
```

---

## Part M1-B: CoreBluetooth & iPadOS SwiftUI App (Requires Xcode Installed for iPadOS Build & Self-Signing)

> **Prerequisite for iPadOS `xcodebuild` / Simulator / Device signing (Tasks 8–10):** `CentralCoordinatorTests` and `HoyiPresentationTests` run directly on macOS via `swift test` without Xcode; compiling the `HoyiApp` iPadOS target and self-signing onto your iPad requires installing Xcode from the Mac App Store, selecting it with `sudo xcode-select -s /Applications/Xcode.app/Contents/Developer`, copying `Config/LocalSigning.xcconfig.example` → `Config/LocalSigning.xcconfig`, and filling in personal `DEVELOPMENT_TEAM` and `PRODUCT_BUNDLE_IDENTIFIER`.

### Task 8: `HoyiBluetooth` CoreBluetooth Driver & Single-Target iPadOS Project Config

**Files:**
- Create: `Sources/HoyiBluetooth/CoreBluetoothGattDriver.swift`
- Create: `Sources/HoyiBluetooth/CentralManagerCoordinator.swift`
- Create: `Config/Info.plist`
- Create: `project.yml` (XcodeGen single-target `HoyiApp` + optional `OpenHOYI-Mock` scheme)
- Test: `Tests/HoyiBluetoothTests/CentralCoordinatorTests.swift`

**Interfaces:**
- Consumes: `HoyiProtocol` (`ScaleAdvertisementClassifier`, `ScaleAdapterRegistry`), `HoyiSession` (`GattTransportDriver`, `DeviceSession`, `DeviceConnectionGate`, `DeviceIdentity`), `HoyiDiagnostics` (`TraceStore`).
- Produces:
  - `public final class CoreBluetoothGattDriver: NSObject, GattTransportDriver` (implements connect via `retrievePeripherals(withIdentifiers:)` / live scan, strict unique Service/Characteristic discovery matching `KnownGatt` + Acaia/DiFluid dynamic binders, `setNotifyValue(true, for:)`, writes using protocol-mandated `.withResponse`/`.withoutResponse`, reads `peripheral.maximumWriteValueLength(for:)`, never calls private bonding APIs, tags all delegate callbacks by `generation`)
  - `public actor CentralManagerCoordinator` (single coffee owner + single scale owner, scan lease arbitration, rejects scans/device switches while `DeviceConnectionGate.isUnsettled`, forcibly tears down live BLE when entering `.mock` mode)
  - Valid `Info.plist` declaring Universal orientations (`UISupportedInterfaceOrientations` portrait/landscape for iPhone + `UISupportedInterfaceOrientations~ipad` all 4 orientations for iPad), `NSBluetoothAlwaysUsageDescription`, `NSCameraUsageDescription`, `NSPhotoLibraryAddUsageDescription`, `NSLocalNetworkUsageDescription`, `NSBonjourServices` (`_openhoyi-sync._tcp`, `_openhoyi-mcp._tcp`), `UIBackgroundModes` (`bluetooth-central`), `CFBundleURLTypes` (`openhoyi`), `UIFileSharingEnabled = true`, `LSSupportsOpeningDocumentsInPlace = true`.
  - `project.yml` sets `TARGETED_DEVICE_FAMILY: "1,2"` (Universal iPhone + iPad single target, consuming only 1 free self-signed App ID).

- [ ] **Step 1: Write failing coordinator & mock-isolation tests in `Tests/HoyiBluetoothTests/CentralCoordinatorTests.swift`**

Write `@Test` cases using a mock `BLECentralBackend` protocol pinning:
- `scanBlockedDuringUnsettledExtraction`: coordinator throws `.extractionInProgress` when scanning or switching coffee/scale while extraction is active/unknown.
- `singleSlotClosesOldOwnerBeforeConnectingNew`: connecting a second scale closes old slot first; if close fails, slot enters `.blocked`.
- `enteringMockModeForceDisconnectsLiveBle`: switching runtime mode to `.mock` disconnects active coffee & scale peripherals and rejects further live BLE calls.
- `strictUuidUniquenessRejectsDuplicateServices`: duplicate matching service UUIDs fail discovery instead of guessing first match.

- [ ] **Step 2: Run tests to verify failure**

Run: `cd <repo-root> && swift test --filter CentralCoordinatorTests`
Expected: FAIL.

- [ ] **Step 3: Implement `CoreBluetoothGattDriver.swift`, `CentralManagerCoordinator.swift`, `Config/Info.plist`, and `project.yml`**

Ensure `CoreBluetoothGattDriver` dispatches all `CBCentralManagerDelegate`/`CBPeripheralDelegate` events through a dedicated serial queue into `DeviceSession`, drops callbacks with mismatched `generation`, and logs MAC-free diagnostic summaries via `TraceStore`. Generate `.xcodeproj` via `xcodegen generate` (or commit generated project cleanly).

- [ ] **Step 4: Run Swift tests and verify iPadOS simulator compile**

Run:
```bash
cd <repo-root> && \
swift test --filter CentralCoordinatorTests && \
xcodebuild -project OpenHOYI.xcodeproj -scheme HoyiApp -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```
Expected: `CentralCoordinatorTests` PASS and `xcodebuild` SUCCEEDS with 0 errors.

- [ ] **Step 5: Commit**

```bash
cd <repo-root> && \
git add Sources/HoyiBluetooth Tests/HoyiBluetoothTests Config/Info.plist project.yml && \
git commit -m "feat(bluetooth): implement CoreBluetooth GATT driver, single-slot coordinator, and iPad project spec"
```

---

### Task 9: `HoyiPresentation` & `HoyiApp` M1 — Adaptive iPad Shell, Design System, Typography, Bilingual & Mock Sandbox Switch

**Files:**
- Create: `Sources/HoyiPresentation/TaskLayoutMetrics.swift`
- Create: `Sources/HoyiPresentation/HoyiThemeTokens.swift`
- Create: `Sources/HoyiPresentation/HoyiFontPolicy.swift`
- Create: `Sources/HoyiPresentation/PreheatShellPolicy.swift`
- Create: `Sources/HoyiApp/HoyiAppMain.swift`
- Create: `Sources/HoyiApp/Theme/HoyiTheme.swift`
- Create: `Sources/HoyiApp/Theme/HoyiTypography.swift`
- Create: `Sources/HoyiApp/Shell/AppShellStore.swift`
- Create: `Sources/HoyiApp/Shell/AdaptiveRootShell.swift`
- Create: `Sources/HoyiApp/Shell/PreheatShellStatusCard.swift`
- Test: `Tests/HoyiPresentationTests/LayoutAndThemePolicyTests.swift`

**Interfaces:**
- Consumes: `HoyiSession` (`MockDeviceRuntime`, `BrewPreparation`, `ExtractionController`), `HoyiBluetooth` (`CentralManagerCoordinator`), `HoyiData` (`StorageSandbox`, `PreferencesStore`, `FactoryCurveCatalog`).
- Produces:
  - `HoyiTheme` (light/dark × `studio` default / `classic` × 4 palettes; **locked immutable semantic colors**: pressure `#176BD1/#8CB8FF`, flow `#087A78/#83D6D0`, temp `#B4414C/#FF8792`, weight `#CC7027/#FFBA78`, alarm/stop `#D9413C/#CF403D`, 4 stage colors)
  - `HoyiTypography` (SwiftUI `EnvironmentValues.hoyiFontScale`: `small 0.9 / medium 1.0 / large 1.1`, locks `.dynamicTypeSize(.medium)` so system font scale never compounds, exposes only allowed weights `300/400/500/550/700`, enforces `.frame(minWidth: 48, minHeight: 48)` helper)
  - `TaskLayoutMetrics` (pure layout calculator: Rail when `!portrait && width >= 600` [80..104pt], Bottom bar otherwise; two-pane when `!portrait && width >= 840 && height >= 360`; chart `allScales` when `availableWidth >= 320` else `focusedScale`)
  - `AdaptiveRootShell` (keeps all 6 root tab states alive in `ZStack`/opacity without tearing down views on switch; hides only `beans`/`scale`; enforces `ExtractionNavigationLock`; top `MOCK` banner in mock sandbox mode; sets `UIApplication.shared.isIdleTimerDisabled = true` while awake/connected/brewing)
  - `PreheatShellStatusCard` (strict `0pt` geometry invariant: dot turns amber `● 预热`, button swaps to `取消预热`, `holdingReady` sleep chains `brewWait(0) -> sleepNow()`)
  - Runtime locale switching (`zh-Hans` / `en` independent of iPadOS language via bundle lookup on `Localizable.xcstrings`)

- [ ] **Step 1: Write failing unit tests for layout breakpoints, theme color locks, font scale & preheat state in `Tests/HoyiPresentationTests/LayoutAndThemePolicyTests.swift`**

Write `@Test` cases pinning:
- **Review Focus #5 (`layoutBreakpointsCoverSplitViewAndLandscapeIpad`)**: `360×800` narrow Split View → `.bottomBar`, single pane, `.focusedScale`; `390×844` standard iPhone & `440×956` iPhone 18 Pro Max portrait → `.bottomBar`, single pane, `.allScales` (`440pt` has `>=320pt` chart width); `956×440` iPhone 18 Pro Max landscape → `.rail`, two-pane (`>=840×360`), `.allScales`; `1024×768` iPad landscape → `.rail`, two-pane, `.allScales`; `768×1024` iPad portrait → `.bottomBar`, single pane.
- `semanticColorsImmutableAcrossAllFourPalettes`: pressure/flow/temp/weight/alarm/stop hex values stay identical across `classic`, `sea-salt`, `coffee`, and `graphite`.
- `fontScaleIndependentAndWeightWhitelist`: `small=0.9`, `medium=1.0`, `large=1.1`; allowed weights contain only `{300, 400, 500, 550, 700}`.
- `navigationVisibilityNeverHidesCoreFourTabs`: hiding `brew/curves/history/settings` is rejected; `beans`/`scale` toggle cleanly.

- [ ] **Step 2: Run tests to verify failure**

Run: `cd <repo-root> && swift test --filter LayoutAndThemePolicyTests`
Expected: FAIL.

- [ ] **Step 3: Implement `HoyiPresentation` policies (`TaskLayoutMetrics`, `HoyiThemeTokens`, `HoyiFontPolicy`, `PreheatShellPolicy`) and `HoyiApp` shell views (`HoyiAppMain`, `HoyiTheme`, `HoyiTypography`, `AppShellStore`, `AdaptiveRootShell`, `PreheatShellStatusCard`)**

Wire `AppShellStore` to manage runtime switching between `.live` (`CentralManagerCoordinator` + `StorageSandbox.live`) and `.mock` (`MockDeviceRuntime` + `StorageSandbox.mock`), cleanly disconnecting BLE before switching. Register `noto_sans_sc_variable.ttf` in `Info.plist` (`UIAppFonts`).

- [ ] **Step 4: Run tests and build iPadOS app**

Run:
```bash
cd <repo-root> && \
swift test --filter LayoutAndThemePolicyTests && \
xcodebuild -project OpenHOYI.xcodeproj -scheme HoyiApp -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```
Expected: PASS and 0-error iPadOS simulator build.

- [ ] **Step 5: Commit**

```bash
cd <repo-root> && \
git add Sources/HoyiPresentation Sources/HoyiApp Tests/HoyiPresentationTests && \
git commit -m "feat(app): build HoyiPresentation policies, adaptive iPad root shell, theme/typography, and mock sandbox"
```

---

### Task 10: `HoyiApp` M1 — Core Brewing Pages (Home, Live Extraction + Dynamic Island, Basic History, Devices & Settings)

**Files:**
- Create: `Sources/HoyiPresentation/ExtractionIslandPolicy.swift`
- Create: `Sources/HoyiApp/Home/HomeView.swift`
- Create: `Sources/HoyiApp/Home/BoilerTemperatureDialView.swift`
- Create: `Sources/HoyiApp/Extraction/ExtractionView.swift`
- Create: `Sources/HoyiApp/Extraction/LiveExtractionCanvasChart.swift`
- Create: `Sources/HoyiApp/Extraction/ExtractionDynamicIslandView.swift`
- Create: `Sources/HoyiApp/History/HistoryListAndDetailView.swift`
- Create: `Sources/HoyiApp/Devices/DeviceConnectionView.swift`
- Create: `Sources/HoyiApp/Devices/MachineSettingsView.swift`
- Create: `Sources/HoyiApp/Devices/AppSettingsM1View.swift`
- Test: `Tests/HoyiPresentationTests/DynamicIslandPriorityTests.swift`

**Interfaces:**
- Consumes: Tasks 2–9 (`HoyiProtocol`, `HoyiSession`, `HoyiBluetooth`, `HoyiData`, `HoyiDiagnostics`, `AppShellStore`, `HoyiTheme`, `HoyiTypography`).
- Produces: Complete playable M1 iPad application supporting:
  - **Home (`HomeView`)**: Two-pane landscape layout (left: boiler dial with **in-place readback, zero confirmation banner/toast/layout shift**, live readings showing `"—"` when stale, active curve + quick slots; right: connection status + scale tare + sleep/preheat actions). Fresh blocking alarms surface above primary actions.
  - **Curves M1 Picker**: Browse/search/filter all 100 factory curves, inspect stage sparkline & `FactoryWireProof` badge, select active curve or assign quick slots 1–5 (full custom editor & sequences come in M2).
  - **Live Extraction (`ExtractionView`)**: 60fps SwiftUI `Canvas` 4-metric chart (pressure/flow/temp/weight, `>=320pt` all-scales vs focused-scale), **7-priority `ExtractionDynamicIslandView`** (`0pt` height when idle, max 1 primary pill + `+N ▾` popover), explicit 2-step confirmation before start, fixed red emergency stop button during active/unknown shots, persistent read-only software-tare hint when connected to a read-only scale.
  - **Basic History (`HistoryListAndDetailView`)**: Two-pane list/detail on `>=840pt`, distinguishes `ENDED_OBSERVED` vs `UNKNOWN`, renders saved TSV sample curve with "uncalibrated scale weight" notice.
  - **Devices, Machine Settings & App Settings**: Coffee & scale BLE scan/connect (showing live protocol badge & battery), 6-digit password Keychain prompt, machine settings readback & guarded writes (brew/steam temp, compensation, modes, standby, weekly sleep schedule, cup reset, manual recovery confirmation), M1 App Settings (appearance dark/light/studio/palette, 3-tier font size preview/apply, language switch, idle-timer toggle, Mock sandbox toggle, diagnostic ZIP export).

- [ ] **Step 1: Write failing tests for 7-level Dynamic Island priority & boiler readback rules in `Tests/HoyiPresentationTests/DynamicIslandPriorityTests.swift`**

Write `@Test` cases pinning:
- `dynamicIslandIdleHasZeroPills`: when no alarms/issues exist, `primaryPill == nil` and `overflowCount == 0`.
- `dynamicIslandStrictSevenTierPriority`: `P1_CRITICAL_ALARM` (`C1..C14`, `bit15`, ignoring `C16`) > `P1_CONTROL_UNRESPONSIVE` > `P1_START_UNRESPONSIVE` > `P2_UNKNOWN_WRITE` > `P3_UNCONFIRMED_DOSE` (auto-hidden while brewing) > `P4_COOLING_GUIDE` (Studio idle `compensatedTemp > target + 1.0°C`) > `P5_RECONNECTED_NOTICE`; verifies exact primary selection and overflow folding.
- `staleTelemetryDisplaysEmDashPlaceholder`: expired (`>1500ms`) readings render `"—"` instead of stale cached numbers.

- [ ] **Step 2: Run tests to verify failure**

Run: `cd <repo-root> && swift test --filter DynamicIslandPriorityTests`
Expected: FAIL.

- [ ] **Step 3: Implement `ExtractionIslandPolicy.swift` and all M1 SwiftUI views (`HomeView`, `BoilerTemperatureDialView`, `ExtractionView`, `LiveExtractionCanvasChart`, `ExtractionDynamicIslandView`, `HistoryListAndDetailView`, `DeviceConnectionView`, `MachineSettingsView`, `AppSettingsM1View`)**

Ensure zero transient Toasts for safety/blocking notices, strict `>=48×48pt` hit targets, and preserved editor/form draft text across font-size changes and Split View resizes.

- [ ] **Step 4: Run full unit test suite, build iPad Simulator, and run Mock E2E smoke checklist**

Run:
```bash
cd <repo-root> && \
swift test && \
xcodebuild -project OpenHOYI.xcodeproj -scheme HoyiApp -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build
```
Verify on iPad & iPhone Simulator (iPad landscape `1194×834`, Split View narrow `375×834`, and iPhone 18 Pro Max portrait `440×956` & landscape `956×440` verifying safe-area/system Dynamic Island clearance and bottom stop button reachability, light & dark, font `small`/`large`, `zh-Hans`/`en`):
1. Enable Mock sandbox → verify `MOCK` banner and zero real BLE calls.
2. Select a factory curve → start Studio preheat → verify `0pt` shell amber dot & cancel button → complete preheat.
3. Confirm & run a simulated shot → observe 4-metric 60fps `Canvas` curve & fixed red Stop button → complete shot → inspect in History list & detail.
4. Inject `UNKNOWN` outcome via Mock controls → verify navigation lock, `P2_UNKNOWN_WRITE` / unknown recovery banner, and explicit manual confirmation clear.
5. Export diagnostic ZIP and verify decompressed `.jsonl` + `metadata.json`.

*(Hardware acceptance on real HOYI machine & scale happens after self-signing onto your physical iPad, starting strictly with read-only connect/auth/`0x83`/`0x40` & scale weigh/tare before controlled heating/brewing.)*

- [ ] **Step 5: Commit**

```bash
cd <repo-root> && \
git add Sources/HoyiPresentation Sources/HoyiApp Tests/HoyiPresentationTests && \
git commit -m "feat(app): complete M1 core brewing, live canvas chart, dynamic island, history, and settings UI"
```

---

## Subsequent Milestones (Separate Plans After M1 Verification)

- **M2 Plan (`2026-12-xx-m2-daily-driver.md`)**: Custom curve editor, multi-stage sequence editor, QR/clipboard/xBloom import & share, `bean_inventory_v1.bin` binary ledger + bean archive/preparation/today's menu, brew review & 5-metric uninterpolated two-cup comparison, `ShotShare`/`CurveShare` Porcelain/Obsidian full-color poster workbench + CSV export, 4-palette + cross-pane aligned photo wallpaper translucency, 14-clip brew feedback audio, and Android-compatible bidirectional ZIP backup + external-folder 5-copy rotation (`LegacyHistory`/`LegacyCurve` lossless passthrough).
- **M3 Plan (`2026-12-xx-m3-peripherals-ai-lan.md`)**: `CLzma1` pure-C 8 KiB no-EOPM LZMA1 target, Supvan T50 Pro BLE 7E5A printing + no-chip RFID injection, AirPrint vector PDF & 2× PNG shot export, `DeviceHub` 6-item split workbench, `HoyiAI` (DeepSeek SSE, multimodal/OCR, 200k compaction, 16 tools + 4 proposals, automatic 3-line shot review), and `HoyiNetwork` (`Network.framework` Bonjour + BeanShelf 9-endpoint HMAC sync + Open MCP 26-tool Streamable HTTP/SSE server with decoupled wire appId).
