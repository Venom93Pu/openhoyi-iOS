# OpenHOYI iOS / iPadOS M2（完整日常主力版）Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use `superpowers:subagent-driven-development` (recommended) or `superpowers:executing-plans` to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Deliver M2 (Daily Driver) of the standalone private Universal Swift 6 / SwiftUI app (`openhoyi-iOS`) — adding custom curve & multi-stage sequence editing/execution, QR/clipboard/xBloom import, byte-compatible `bean_inventory_v1.bin` + bean metadata/preparation/today menu, brew journal & 5-metric zero-interpolation dual-shot comparison, Porcelain/Obsidian 1080px share posters & 6-column CSV export, cross-pane aligned photo wallpaper, 14-clip extraction-complete audio feedback, and Android-bidirectional `openhoyi-app-backup` ZIP backup with external 5-copy auto-rotation.

**Architecture:** All binary codecs, UTF-16 canonical JSON SHA-256 stores, zero-SSRF xBloom link/recipe mapping, delayed bean deduction classifier, dual-shot 5-metric projection, CSV formatter, wallpaper/audio policies, and bidirectional ZIP backup engine live in zero-UI SwiftPM modules (`HoyiProtocol`, `HoyiData`, `HoyiPresentation`) verified directly via `swift test` (**M2-A: Tasks 1–7**). CoreBluetooth custom/sequence dispatch wiring, CoreGraphics 1080px poster rendering, Vision QR scanning, `AVAudioPlayer` playback, Security-Scoped Bookmark external rotation, and Universal SwiftUI views layer cleanly inside `HoyiBluetooth` and the single `HoyiApp` target (**M2-B: Tasks 8–11**), verified via Xcode 27.3 on iPad Pro 13-inch and iPhone 18 Pro Max simulators.

**Tech Stack:** Swift 6.4+ (`actor`, `async/await`, `Swift Testing`), SwiftPM, `Foundation`/`CryptoKit`/`CoreGraphics`/`ImageIO`/`AVFoundation`/`Vision`/`UniformTypeIdentifiers`, `CoreBluetooth`, SwiftUI + `@Observable` (iOS / iPadOS 17.0+), XcodeGen (`project.yml`), XCUITest (`HoyiAppUITests`).

**Spec:** [2026-12-29-ipad-architecture-design.md](../specs/2026-12-29-ipad-architecture-design.md) & OpenSpec [m2-daily-driver](../../../openspec/changes/m2-daily-driver/specs/m2-daily-driver/spec.md).

---

## Global Constraints

- **Upstream boundary:** `../openhoyi` is read-only; NEVER commit, branch, or push to `boolean93/openhoyi`.
- **Public safety & privacy:** Personal GitHub identity only (`Venom93Pu <6291759+Venom93Pu@users.noreply.github.com>`); zero company assets, internal URLs, local absolute paths, or signing credentials in code, tests, docs, or commits; run `python3 scripts/audit_public_safety.py` (0 findings) before every push.
- **OpenSpec SDD gate:** Every feature/schema/config change stays aligned with `openspec/changes/m2-daily-driver/` and passes `openspec validate --all --strict --no-interactive` with 0 errors and 0 warnings.
- **Single-target Universal self-signing:** Keep 1 Application Target (`HoyiApp`, `TARGETED_DEVICE_FAMILY: "1,2"` for iPad + iPhone 18 Pro Max `440×956pt` / `956×440pt`); no App Extensions, no CloudKit, no third-party RUM/analytics, no Classic BT SPP / TCP 9100 printing.
- **Hardware safety invariants (zero regression from M1):** Firmware `1.1.3`–`1.1.6` whitelist; `0xBFFF` blocking alarm mask; never treat GATT write callback as execution; no auto-retry on `UNKNOWN` writes/extractions; `F_FULLFSYNC` marker-first barriers; `live/` vs `mock-sandbox/` physical isolation; real-hardware BLE custom-curve/sequence paths explicitly marked pending physical HOYI verification.
- **UI & visual invariants:** Fixed semantic curve/metric/alarm/stop colors never shift with brand palettes; independent 3-tier font scale (`0.9x`/`1.0x`/`1.1x`, weights `300/400/500/550/700`); `>= 48×48pt` tap targets; `0pt` preheat shell invariant; in-place boiler readback; solid/frosted readability backing over photo wallpaper; never use transient Toasts for safety/permission/blocking alerts.

## Review Focus

1. **Emoji & NUL cross-platform byte parity (`MUTF-8` & UTF-16 canonical SHA-256):** Bean or curve names containing supplementary-plane emoji (e.g. `🫘` `U+1FAD8`) or `U+0000` must encode via Java `MUTF-8` (6-byte CESU-8 surrogate pairs) in `bean_inventory_v1.bin` and use UTF-16 code unit counts (`str.utf16.count`) + UTF-16 lexicographical key sorting in canonical JSON checksums so Android ↔ iOS migration never triggers corruption errors → pinned in **Task 1 & Task 4**.
2. **Backflush, short rinse, insufficient stock & 2h passive clock-drift in delayed bean deduction:** High-pressure low-water backflushes, `<12s` manual rinses, `UNKNOWN`/`NOT_STARTED` shots, or passive shots outside `0 <= nowMs - readyAt <= 7_200_000ms` (or missing timestamps) must never deduct `BeanInventory` and must release claims back to ready-for-brew; insufficient stock must associate the journal entry without throwing or negative balances; `shot-revert:<shotId>` must refund idempotently without clearing tasting notes → pinned in **Task 5**.
3. **xBloom SSRF, HTTP redirect blocking, oversized payload & temperature-span rejection:** User URLs targeting localhost/private IPs, HTTP 3xx redirects, `>1 MiB` responses, tea recipes (`cupType == 4`), temperatures `<80°C`/`>105°C`, or multi-pour span `>5°C` must fail cleanly without issuing any request outside the 3 hardcoded HTTPS xBloom APIs → pinned in **Task 3**.
4. **Cross-segment net liquid weight rejection & zero-interpolation dual-shot comparison / CSV:** Any shot containing `beverageSegmentId > 0` must report `Unavailable.NET_SEGMENTS` (never subtracting across scale zero/reconnect resets); gaps `>1500ms` and scrub probes `>300ms` past endpoints must break / return `nil` (`"—"`) with zero interpolation; missing scale values or temperatures outside `40.0..120.0°C` must serialize as empty CSV cells → pinned in **Task 6**.
5. **Malicious/corrupt ZIP backups, secret exclusion, symlink guards & external folder `PERMISSION_LOST`:** ZIPs with `../`, symlinks, `>10,000` entries, `>32 MiB` file, `>256 MiB` total, tampered SHA-256, or `schemaVersion > 1` must be rejected cleanly (with atomic rollback on mid-restore I/O errors); Keychain credentials, BLE bindings, recovery markers, and `draft-*.jpg` must never enter backups; 5-copy rotation must touch only `openhoyi-auto-backup-*.zip` and bookmark loss must persist `PERMISSION_LOST` → pinned in **Task 7 & Task 11**.

---

## File Structure

```text
Sources/
├── HoyiProtocol/
│   ├── CurveSequenceCatalog.swift               # 10 read-only presets (5 AUTO_POUR + 5 xBloom CUSTOM_GROUP)
│   ├── CustomCurveAdapters.swift                # CustomCurveAdapter, CustomPressureCurveAdapter, CustomCurveFingerprint, sequence helpers
│   └── XBloomLinkParser.swift                   # Zero-SSRF xBloom link parser + recipe JSON -> DecodedCurveShare mapper
├── HoyiData/
│   ├── ModifiedUTF8.swift                       # Java DataInput/OutputStream MUTF-8 codec
│   ├── CanonicalJSONChecksum.swift              # UTF-16 canonical JSON serializer + SHA-256 verifier
│   ├── StorageSandbox.swift                     # Modify: add filesDirectory (files/) & backgroundsDirectory (page-backgrounds/)
│   ├── PreferencesStore.swift                   # Modify: all 22 backup preference groups + curves.selected migration
│   ├── ShotHistoryStore.swift                   # Modify: widen sample ID whitelist [A-Za-z0-9_-]{1,80} + TSV bridge helpers
│   ├── CustomCurveStore.swift                   # custom_curves_v1.json (v1/v2, 6s undo soft-delete, clearedBindings, revision/epoch)
│   ├── CurveSequenceStore.swift                 # curve_sequences_v1.json (v1, archived, clearedBindings)
│   ├── CurveUsageLedger.swift                   # curve_usage_v1.tsv (Base64URL TSV + optional 64-hex fingerprint)
│   ├── CurveLibrary.swift                       # PresetSlots (<id>#<uuid>, "empty") + unified catalog (100 factory + custom + 10 presets + user seq)
│   ├── XBloomCurveImporter.swift                # URLSession client pinned to 3 hardcoded HTTPS APIs, no redirects, 8s/1MiB
│   ├── BeanInventoryStore.swift                 # bean_inventory_v1.bin (Big-Endian MUTF-8, v1/v2 decode, v2 write, SHA-256, idempotent eventId)
│   ├── BeanMetadataStore.swift                  # bean_metadata_v1.json (v1..v3, field-level updatedAt, BeanPhase, BeanCost)
│   ├── TodayBeanMenuStore.swift                 # prefs/today_bean_menu.json typed curation store
│   ├── BeanPreparationStore.swift               # bean_preparation_v1.json + RealExtractionClassifier + 2h passive claim + shot-revert
│   ├── BrewJournalStore.swift                   # brew_journal_v1.json (schema 1..5, short rinse filter)
│   ├── PassthroughDocumentStores.swift          # Lossless validated containers: legacy_history, legacy_curves, bean_sync_links, ai_review_attempts
│   ├── AppBackupSpec.swift                      # 11 CORE_FILES, 22 ALL_PREFERENCES, exclusion lists, path & bomb limits
│   └── AppBackupEngine.swift                    # Streaming ZIP export/validate/transactional restore + 5-copy auto-rotation + PERMISSION_LOST
├── HoyiPresentation/
│   ├── ComparisonProjection.swift               # Exact 5-metric zero-interpolation alignment, scrub math, ComparisonDifferences (NET_SEGMENTS)
│   ├── ShareWorkbenchModels.swift               # Porcelain/Obsidian ShareCardPalette, ShotShare/CurveShare layout specs, tasting text, 6-col CSV
│   ├── WallpaperPolicy.swift                    # page_background ("<choice>|<10..32>"), maskLevel (68..90%), mist/slate gradients, solid backing rules
│   └── BrewFeedbackPolicy.swift                 # 14-clip flow-rate heuristic tracker (1.5 / 2.2 mL/s) & completion eligibility gate
├── HoyiBluetooth/
│   └── LiveRuntimeBridge.swift                  # Modify: wire customPressureStartPermit, customCurveStartPermit & SequenceExecutionController
└── HoyiApp/
    ├── HoyiAppMain.swift                        # Modify: route openhoyi://curve & xBloom URLs into AppShellStore
    ├── Shell/
    │   ├── AppShellStore.swift                  # Modify: wire M2 stores, sequence loop, delayed bean settle, wallpaper, audio, backup
    │   └── AdaptiveRootShell.swift              # Modify: cross-pane aligned WallpaperBackdropLayer + photo-mode solid protection
    ├── Curves/
    │   ├── CustomCurveEditorView.swift          # Pressure & Flow (schema 3) 1..4 stage editor + live sparkline
    │   ├── CurveSequenceEditorView.swift        # AUTO_POUR & CUSTOM_GROUP editor + high-pressure channeling warning
    │   ├── CurveImportWorkbenchView.swift       # Vision QR scanner, photo QR decoder, clipboard/link/xBloom preview & conflict save-copy
    │   └── CurveShareWorkbenchView.swift        # Porcelain/Obsidian 1080px poster preview, note, passphrase & PNG share
    ├── Beans/
    │   ├── BeansWorkbenchView.swift             # Bean inventory list/detail, Today Bean Menu, phase & cost badges, prepare dose
    │   └── BeanEditorSheets.swift               # Add batch, adjust stock, edit v3 bean/batch metadata
    ├── History/
    │   ├── HistoryListAndDetailView.swift       # Modify: BrewJournal review editor, bean revert, compare trigger, share/CSV trigger
    │   ├── DualShotComparisonView.swift         # 5-metric zero-interpolation dual Canvas + scrub readout + 4-tile delta card
    │   └── ShotShareWorkbenchView.swift         # Porcelain/Obsidian 1080px poster renderer, toggles, note copy, PNG & CSV share
    ├── Media/
    │   ├── PosterCardRenderer.swift             # CoreGraphics 1080px off-screen ShotShare & CurveShare + CoreImage QR renderer
    │   ├── WallpaperImageNormalizer.swift       # EXIF orientation bake, #DCDCDC alpha flatten, <=2048px/4MP JPEG Q88 strip + atomic swap
    │   └── BrewFeedbackAudioPlayer.swift        # AVAudioSession (.duckOthers) + 2-clip serial AVAudioPlayer with interrupt/failure guards
    └── Devices/
        ├── AppSettingsM1View.swift              # Modify: integrate Wallpaper picker/slider, Brew Feedback toggle/preview, Backup & 5-copy folder UI
        └── BackupFolderCoordinator.swift        # UIDocumentPickerViewController folder bookmark + NSFileCoordinator 5-copy rotation & PERMISSION_LOST
Tests/
├── HoyiProtocolTests/XBloomAndShareImportTests.swift
├── HoyiDataTests/
│   ├── CurveCatalogAndStoreTests.swift
│   ├── BeanInventoryAndMetadataTests.swift
│   ├── BeanPreparationAndJournalTests.swift
│   └── AppBackupEngineTests.swift
└── HoyiPresentationTests/
    ├── ComparisonAndShareTests.swift
    └── WallpaperAndAudioPolicyTests.swift
UITests/HoyiAppUITests/HoyiAppSimulatorSmokeTests.swift  # Modify: add M2 Mock E2E smoke test covering curves, beans, comparison, wallpaper, backup
```

---

## Part M2-A: Pure SwiftPM Data, Ledger, Comparison & Backup Core (Runnable via `swift test`)

### Task 1: Foundation Codecs (`ModifiedUTF8`, `CanonicalJSONChecksum`), 10 Sequence Presets, Curve Adapters & Sandbox/Prefs Expansion

**Files:**
- Create: `Sources/HoyiProtocol/CurveSequenceCatalog.swift`
- Create: `Sources/HoyiProtocol/CustomCurveAdapters.swift`
- Create: `Sources/HoyiData/ModifiedUTF8.swift`
- Create: `Sources/HoyiData/CanonicalJSONChecksum.swift`
- Modify: `Sources/HoyiData/StorageSandbox.swift`
- Modify: `Sources/HoyiData/PreferencesStore.swift`
- Modify: `Sources/HoyiData/ShotHistoryStore.swift`
- Test: `Tests/HoyiDataTests/CurveCatalogAndStoreTests.swift`

**Interfaces:**
- Consumes: `CustomCurveDocument`, `CurveSequenceDocument`, `StartParameters`, `CustomCurveStartPolicy`, `CustomPressureStartPolicy`, `CustomCurveFirmwarePolicy` from `HoyiProtocol`.
- Produces:
  - `public enum ModifiedUTF8 { public static func encode(_ string: String) throws -> Data; public static func decode(_ data: Data) throws -> String }` (Java `DataOutputStream.writeUTF` / `readUTF` compatible, 6-byte surrogate pairs for U+10000+, `0xC0 0x80` for U+0000, max 65535 encoded bytes).
  - `public enum CanonicalJSONChecksum { public static func canonical(_ value: Any) throws -> String; public static func sha256Hex(_ value: Any) throws -> String }` (UTF-16 code-unit length `s.utf16.count`, UTF-16 lexicographical key sort).
  - `public enum CurveSequenceCatalog { public static let allPresets: [CurveSequenceDocument] }` (exact 10 read-only presets: 5 `AUTO_POUR` + 5 xBloom `CUSTOM_GROUP` with deterministic UUIDv3 step IDs).
  - `public enum CustomCurveAdapter` / `CustomPressureCurveAdapter` / `CustomCurveFingerprint` (`custom-curve-parameters-v1|...` SHA-256) / `CurveSequenceDocument.fingerprint`.
  - `StorageSandbox.filesDirectory` (`files/`), `StorageSandbox.backgroundsDirectory` (`page-backgrounds/`); all 22 `PreferenceGroup` cases; `ShotHistoryStore` sample ID regex `[A-Za-z0-9_-]{1,80}` + TSV export/import bridge methods.

- [ ] **Step 1: Write failing tests in `Tests/HoyiDataTests/CurveCatalogAndStoreTests.swift`**
  - Pin **Review Focus #1**: `ModifiedUTF8` roundtrips ASCII, CJK, `U+0000` (`[0xC0, 0x80]`), and supplementary emoji `"🫘"` (`U+1FAD8` → 6-byte CESU-8 `[0xED, 0xA0, 0xBE, 0xED, 0xBB, 0x98]`), rejecting truncated sequences and >65535-byte payloads.
  - Pin **Review Focus #1**: `CanonicalJSONChecksum` matches exact upstream SHA-256 vectors including emoji strings (proving UTF-16 length `2` for `"🫘"`, not `1` or `4`).
  - Assert `CurveSequenceCatalog.allPresets.count == 10` (5 `autoPour` + 5 `customGroup`), every preset validates and compiles slot-7 `PlannedRun`s passing `CustomCurveStartPolicy`.
  - Assert `CustomCurveFingerprint.of(_:)` matches upstream formula with uppercase Kotlin enum names (`PRESSURE`/`FLOW`/`FLOW_RAW`) and ignores curve `name` changes.
  - Assert all 22 `PreferenceGroup` raw values match `AppBackupSpec.ALL_PREFERENCES` verbatim and `StorageSandbox` creates `files/` and `page-backgrounds/` strictly inside `live/` or `mock-sandbox/`.
- [ ] **Step 2: Run `swift test --filter CurveCatalogAndStoreTests` and verify failure**
- [ ] **Step 3: Implement `ModifiedUTF8.swift`, `CanonicalJSONChecksum.swift`, `CurveSequenceCatalog.swift`, `CustomCurveAdapters.swift` and update `StorageSandbox.swift`, `PreferencesStore.swift`, `ShotHistoryStore.swift`**
- [ ] **Step 4: Run `swift test --filter 'CurveCatalogAndStoreTests|HoyiDataM1Tests'` and verify PASS**
- [ ] **Step 5: Commit `feat(data,protocol): add MUTF-8, UTF-16 canonical checksum, 10 sequence presets, and M2 sandbox/pref groups`**

---

### Task 2: Custom Curves, Sequences, Usage Ledger, `PresetSlots` & Unified `CurveLibrary`

**Files:**
- Create: `Sources/HoyiData/CustomCurveStore.swift`
- Create: `Sources/HoyiData/CurveSequenceStore.swift`
- Create: `Sources/HoyiData/CurveUsageLedger.swift`
- Create: `Sources/HoyiData/CurveLibrary.swift`
- Test: `Tests/HoyiDataTests/CurveCatalogAndStoreTests.swift` (extend)

**Interfaces:**
- Consumes: Task 1 (`CanonicalJSONChecksum`, `CurveSequenceCatalog`, `CustomCurveAdapter`, `CustomCurveFingerprint`, `StorageSandbox`, `PreferencesStore`).
- Produces:
  - `public actor CustomCurveStore`: `custom_curves_v1.json` (dynamic `storeVersion` 1 vs 2, SHA-256 verify, corruption retains original file, `save`, `importDocument` → `.saved`/`.alreadyExists`/`.conflict`, `delete` atomic `archived` + `clearedBindings`, 6s monotonic `PendingCurveDeletionState` + `undo`, `historicalName(id:)`, `revision` & `manualEditEpoch`).
  - `public actor CurveSequenceStore`: `curve_sequences_v1.json` (`storeVersion = 1`, user `seq-<uuid>` only, preset clone to new `seq-<uuid>` on import, `archived` + `clearedBindings` + 6s undo).
  - `public actor CurveUsageLedger`: `curve_usage_v1.tsv` (`OPENHOYI_CURVE_USES_1` header, Base64URL no-pad `shotId\tcurveId\tstartedAtMs[\tfingerprint]`, immutable fingerprint check).
  - `public enum PresetSlots`: `EMPTY = "empty"`, `bind(id:)` (`<id>#<uuid>` for mutable `draft-`/`seq-`, bare ID for factory/preset), `curveId(slot:raw:)`, slots `1...5`.
  - `public actor CurveLibrary`: unified resolution across 100 factory curves, custom curves, 10 preset sequences, and user sequences; `curves.selected` read with one-way fallback from legacy `presets.active_curve_id`; `permitsSequenceParameters`.

- [ ] **Step 1: Add failing tests in `Tests/HoyiDataTests/CurveCatalogAndStoreTests.swift`**
  - Verify `custom_curves_v1.json` writes `storeVersion = 1` when `archived` & `clearedBindings` are empty, upgrades to `storeVersion = 2` on soft delete, hides deleted curve from `list()`/`find()` while preserving `historicalName(id:)`, restores curve and unaffected quick-slot bindings on 6s undo, and never overwrites a slot rebound to another curve.
  - Verify same-content re-import unarchives without restoring `clearedBindings`; different-content same-ID import returns `.conflict`; corrupted JSON throws without overwriting disk file.
  - Verify `curve_sequences_v1.json` rejects `seq-preset-*` in `documents` unless cloned to `seq-<uuid>`, and `curve_usage_v1.tsv` roundtrips Base64URL rows + rejects conflicting fingerprint overwrite.
  - Verify `CurveLibrary` migrates legacy `presets.active_curve_id` into `curves.selected` cleanly.
- [ ] **Step 2: Run `swift test --filter CurveCatalogAndStoreTests` and verify failure**
- [ ] **Step 3: Implement `CustomCurveStore.swift`, `CurveSequenceStore.swift`, `CurveUsageLedger.swift`, `CurveLibrary.swift`**
- [ ] **Step 4: Run `swift test --filter CurveCatalogAndStoreTests` and verify PASS**
- [ ] **Step 5: Commit `feat(data): add custom curve/sequence stores, usage ledger, PresetSlots, and unified CurveLibrary`**

---

### Task 3: Zero-SSRF xBloom Importer & Unified Curve Import Router

**Files:**
- Create: `Sources/HoyiProtocol/XBloomLinkParser.swift`
- Create: `Sources/HoyiData/XBloomCurveImporter.swift`
- Test: `Tests/HoyiProtocolTests/XBloomAndShareImportTests.swift`

**Interfaces:**
- Consumes: `CurveShareCodec`, `DecodedCurveShare`, `CustomCurveDocument`, `CurveSequenceDocument` from `HoyiProtocol`.
- Produces:
  - `public enum XBloomRegion: String, Equatable, Sendable { case global, china }`
  - `public enum XBloomLinkTarget: Equatable, Sendable { case shareId(id: String, region: XBloomRegion); case collectiveRecipeId(Int64) }`
  - `public enum XBloomImportError: Error, Equatable, Sendable` (`.teaRecipeUnsupported`, `.pourCountOutOfRange`, `.temperatureTooLow`, `.temperatureTooHigh`, `.temperatureSpanTooWide`, `.invalidStageParameter`, `.redirectBlocked`, `.responseTooLarge`, `.httpStatus(Int)`, `.invalidPayload(String)`)
  - `public enum XBloomLinkParser { public static func parse(_ raw: String) -> XBloomLinkTarget?; public static func mapRecipeDetailJSON(_ data: Data) throws -> XBloomMappedImport }`
  - `public enum CurveImportRouter { public static func decodeLocal(_ raw: String) throws -> CurveImportRoute }` (size cap 128 KiB, priority: `CurveShareCodec` link/payload → `CustomCurveDocument` JSON → `CurveSequenceDocument` JSON → `XBloomLinkParser` → error; preserves `unsupportedVersion`).
  - `public actor XBloomCurveImporter` (injectable transport closure + default `URLSession` with `NoRedirectDelegate` calling `completionHandler(nil)`, 3 hardcoded HTTPS endpoints only, 8s timeout, 1 MiB response cap, strict UTF-8).

- [ ] **Step 1: Write failing tests in `Tests/HoyiProtocolTests/XBloomAndShareImportTests.swift`**
  - Pin **Review Focus #3**: test parsing bare & chat-embedded links for `share-h5.xbloom.com?id=...` (GLOBAL), `share-h5.xbloomcoffee.cn?id=...` (CHINA), and `collective.xbloom.com/recipe/12345`; reject arbitrary hosts (`http://127.0.0.1/recipe/1`, `https://evil.com/xbloom.com?id=x`).
  - Pin **Review Focus #3**: mock HTTP transport verifying only the 3 hardcoded HTTPS endpoints are ever requested, HTTP 302 redirect returns `.redirectBlocked`, >1 MiB body returns `.responseTooLarge`, `cupType == 4` throws `.teaRecipeUnsupported`, temp `79°C`/`106°C` or span `6°C` throws exact errors.
  - Verify valid 1-pour xBloom JSON maps to deterministic `draft-<uuidv3>` single flow curve; valid 4-pour maps to deterministic `seq-<uuidv3>` `customGroup` sequence with `pausing` clamped to `4...180` and bypass/grinder note formatted cleanly.
  - Verify `CurveImportRouter` honors exact precedence and surfaces `UnsupportedCurveShareVersion` after CRC-16 check.
- [ ] **Step 2: Run `swift test --filter XBloomAndShareImportTests` and verify failure**
- [ ] **Step 3: Implement `XBloomLinkParser.swift` and `XBloomCurveImporter.swift`**
- [ ] **Step 4: Run `swift test --filter XBloomAndShareImportTests` and verify PASS**
- [ ] **Step 5: Commit `feat(protocol,data): add zero-SSRF xBloom link parser, recipe mapper, and import router`**

---

### Task 4: Byte-Compatible `bean_inventory_v1.bin`, `bean_metadata_v1.json` (v3) & Today Bean Menu

**Files:**
- Create: `Sources/HoyiData/BeanInventoryStore.swift`
- Create: `Sources/HoyiData/BeanMetadataStore.swift`
- Create: `Sources/HoyiData/TodayBeanMenuStore.swift`
- Test: `Tests/HoyiDataTests/BeanInventoryAndMetadataTests.swift`

**Interfaces:**
- Consumes: Task 1 (`ModifiedUTF8`, `CanonicalJSONChecksum`, `StorageSandbox`, `PreferencesStore`).
- Produces:
  - `public struct BeanQuantity` (exact regex `(?:[0-9]+(?:\.[0-9]{1,3})?|\.[0-9]{1,3})` → mg `Int64`, trim-trailing-zero formatter).
  - `public actor BeanInventoryStore`: `files/bean_inventory_v1.bin` (`0x484F5949` BE, v1/v2 decode, v2 write, `ADD=0/CONSUME=1/ADJUST=2`, MUTF-8 strings, optional epochDay & epochMs markers, constant-time trailing SHA-256, full replay balance check, idempotent `eventId`, atomic write before memory commit, corruption preserves disk file).
  - `public actor BeanMetadataStore`: `files/bean_metadata_v1.json` (dynamic minimal schema 1/2/3, UTF-16 canonical SHA-256, field-level `updatedAt` LWW key mapping, `storageStatus` ↔ `archived` linkage, `beanPhase(todayEpochDay:)` where `peakDays` is measured from roast date, `beanCost(doseMg:)`).
  - `public actor TodayBeanMenuStore`: typed wrapper over `prefs/today_bean_menu.json`.

- [ ] **Step 1: Write failing tests in `Tests/HoyiDataTests/BeanInventoryAndMetadataTests.swift`**
  - Pin **Review Focus #1**: encode & decode a binary ledger containing emoji bean name `"耶加雪菲 🫘"`, `ADD` / `CONSUME` / `ADJUST`, both v1 (no `occurredAtEpochMs`) and v2 payloads; assert exact Big-Endian magic `484F5949`, MUTF-8 6-byte surrogate sequence, trailing 32B SHA-256, and zero trailing bytes.
  - Verify duplicate `eventId` with identical `(batchId, kind, deltaMg, batch, reason)` is idempotent (even with different `occurredAtEpochMs`, retaining original timestamp); different parameters throw; flipped bit or trailing garbage throws `InventoryCorruptionError` without touching disk file; balance underflow/overflow rejected.
  - Verify `BeanMetadataStore` auto-selects minimal schema 1/2/3, preserves field-level `updatedAt` (`name` for `displayName`, `roastDateIso` for `roastedOnOverride`), computes `RESTING`/`PEAK`/`DECLINE`/`FROZEN`/`DONE` phases (`peakDays` from roast date), and computes exact `costPerCupYuan`.
- [ ] **Step 2: Run `swift test --filter BeanInventoryAndMetadataTests` and verify failure**
- [ ] **Step 3: Implement `BeanInventoryStore.swift`, `BeanMetadataStore.swift`, `TodayBeanMenuStore.swift`**
- [ ] **Step 4: Run `swift test --filter BeanInventoryAndMetadataTests` and verify PASS**
- [ ] **Step 5: Commit `feat(data): add byte-compatible MUTF-8 bean inventory ledger, v3 metadata sidecar, and today menu`**

---

### Task 5: Delayed Bean Deduction (`bean_preparation_v1.json`), `BrewJournalStore` & Lossless Passthrough Containers

**Files:**
- Create: `Sources/HoyiData/BeanPreparationStore.swift`
- Create: `Sources/HoyiData/BrewJournalStore.swift`
- Create: `Sources/HoyiData/PassthroughDocumentStores.swift`
- Test: `Tests/HoyiDataTests/BeanPreparationAndJournalTests.swift`

**Interfaces:**
- Consumes: Task 4 (`BeanInventoryStore`, `BeanMetadataStore`), `ShotHistoryStore`, `CanonicalJSONChecksum`, `StorageSandbox`.
- Produces:
  - `public enum RealExtractionClassifier`: exact thresholds (`APP_MIN_BREWING_SECONDS=8`, `PASSIVE_MIN_BREWING_SECONDS=12`, `MIN_BEVERAGE_HUNDREDTHS_GRAM=500`, `RIGHT_LEVER_TARGET_STOP_MIN_BEVERAGE=800`, `MIN_NO_SCALE_PASSIVE_PRESSURE=15`, backflush peak `50` / high `40` / net water `<200` / post-pressure water `<120`).
  - `public actor BeanPreparationStore`: `files/bean_preparation_v1.json` (`{version: 1, payload: "<str>", sha256: sha256(utf8(payload))}`), `prepare` (zero stock mutation), `claim`, `claimPassive(shotId:nowMs:maxAgeMs:7_200_000)` (rejects nil timestamp, negative drift, or >2h), `settlePending` (`shot-dose:<shotId>` idempotent deduct, `SETTLED_INSUFFICIENT_STOCK` still links journal), `revertSettledShot` (`shot-revert:<shotId>` refund + preserve tasting notes), and `unconfirmedDoseForIsland(active:)`.
  - `public actor BrewJournalStore`: `files/brew_journal_v1.json` (schema 1..5 UTF-16 canonical SHA-256, `(beanId==nil)==(beanName==nil)`, `notesUpdatedAtMs` updates only on tasting/grind/rating edits, short `<12s` manual rinse hiding, cold-start non-terminal downgrade to `UNKNOWN`).
  - `public enum PassthroughDocumentValidator`: strict structural validation for lossless backup passthrough of `legacy_history.json` (<=16 MiB), `legacy_curves.json` (<=16 MiB), `bean_sync_links_v1.json` (schema 1 canonical SHA-256), and `ai_automatic_shot_review_attempts_v1.json` (<=2 MiB, `READY` requires `1..360` text).

- [ ] **Step 1: Write failing tests in `Tests/HoyiDataTests/BeanPreparationAndJournalTests.swift`**
  - Pin **Review Focus #2**: prepared dose leaves inventory untouched; claiming with `UNKNOWN`, `<12s` manual rinse, or high-pressure low-water backflush releases claim back to ready-for-brew with 0 deduction; valid `ENDED` shot deducts once with `shot-dose:<id>` and links `BrewJournalStore`; insufficient balance associates journal without throwing; `revertSettledShot` refunds via `shot-revert:<id>` and keeps grind/taste/rating intact; passive auto-claim rejects nil timestamp, negative clock drift, and `>7_200_000ms` age.
  - Verify `BrewJournalStore` schema 3/4/5 selection, SHA-256 corruption retention, and `notesUpdatedAtMs` invariance on bean-only edits.
  - Verify `PassthroughDocumentValidator` validates and rejects malformed `legacy_history.json`, `legacy_curves.json`, `bean_sync_links_v1.json`, and `ai_automatic_shot_review_attempts_v1.json`.
- [ ] **Step 2: Run `swift test --filter BeanPreparationAndJournalTests` and verify failure**
- [ ] **Step 3: Implement `BeanPreparationStore.swift`, `BrewJournalStore.swift`, `PassthroughDocumentStores.swift`**
- [ ] **Step 4: Run `swift test --filter BeanPreparationAndJournalTests` and verify PASS**
- [ ] **Step 5: Commit `feat(data): add delayed bean preparation, real-extraction classifier, brew journal, and passthrough validators`**

---

### Task 6: `HoyiPresentation` — Dual-Shot 5-Metric Comparison, Share/CSV Models, Wallpaper & 14-Clip Audio Policies

**Files:**
- Create: `Sources/HoyiPresentation/ComparisonProjection.swift`
- Create: `Sources/HoyiPresentation/ShareWorkbenchModels.swift`
- Create: `Sources/HoyiPresentation/WallpaperPolicy.swift`
- Create: `Sources/HoyiPresentation/BrewFeedbackPolicy.swift`
- Test: `Tests/HoyiPresentationTests/ComparisonAndShareTests.swift`
- Test: `Tests/HoyiPresentationTests/WallpaperAndAudioPolicyTests.swift`

**Interfaces:**
- Consumes: `ShotPoint`, `ShotHistoryEntry`, `HoyiThemeTokens`, `ExtractionIslandColors` from `HoyiData` / `HoyiPresentation`.
- Produces:
  - `public enum ComparisonMetric: CaseIterable { case pressure, water, temperature, weight, yield }` (strictly 5 metrics, never `flow`), `ExtractionReference.align`, `ComparisonChartProjection` (gap `>1500ms`, water reset, yield `beverageSegmentId` break), `ChartScrubMath` (`maxSnapGapMs = 1500`, `maxEdgeToleranceMs = 300`, zero interpolation), `ComparisonDifferences.summarize` (4 delta tiles + `Unavailable.netSegments` whenever any `(beverageSegmentId ?? 0) > 0`).
  - `public struct ShareCardPalette` (exact Porcelain & Obsidian hex tables), `ShotShareOptions` / `CurveShareOptions`, `ShotShareTextFormatter.formatShotNoteText`, `ShotCsvExporter.formatCSV` (6 columns, POSIX decimals, empty string for missing/out-of-range `40..120°C`, no BOM).
  - `public struct PageBackgroundConfig` (`solid`/`mist`/`slate`/`photo:<lowercase-uuid>`, strength clamped `10...32`, `maskLevel = 100 - strength`, encode/decode `"<choice>|<strength>"`, mist/slate gradient hex pairs, `photoScrimAlpha = 96/255`).
  - `public enum BrewFeedbackLevel: String { case bravo, highFlow, lowFlow }` + `public struct BrewFeedbackTracker` (exact `1.5` / `2.2` mL/s boundaries, short bean-settled fallback, completion eligibility gate, deterministic 2-clip `[intro, voice]` filename mapping to all 14 bundled audio clips).

- [ ] **Step 1: Write failing tests in `Tests/HoyiPresentationTests/ComparisonAndShareTests.swift` and `WallpaperAndAudioPolicyTests.swift`**
  - Pin **Review Focus #4**: assert `ComparisonMetric.allCases` is strictly `[.pressure, .water, .temperature, .weight, .yield]`; assert gap `>1500ms` splits segments, scrub at `>300ms` outside segment returns `nil` (zero interpolation), water reset yields `.waterReset`, and any `beverageSegmentId > 0` returns `Unavailable.netSegments`.
  - Pin **Review Focus #4**: assert `ShotCsvExporter.formatCSV` outputs exact 6-column header, omits negative `elapsedMs`, outputs empty cells for `nil` weight/scaleFlow, non-brewing water flow, and temp `<40.0` or `>120.0`, and matches Porcelain/Obsidian palette hexes verbatim.
  - Assert `PageBackgroundConfig` parses valid/invalid UUIDs (fallback `.solid`), clamps strength `10...32` (`maskLevel 68...90`), and preserves `photoWallpaper: true` alpha boost in `ExtractionIslandColors`.
  - Assert `BrewFeedbackTracker` maps `<= 1.5` → `2.mp3 + en_wow_{1..4}.m4a`, `1.5 < rate <= 2.2` → `1.mp3 + en_bravo_{1..4}.m4a`, `> 2.2` → `2.mp3 + en_perfect_{1..4}.m4a`, blocks on active alarm or non-observed end, and honors short-settled fallback.
- [ ] **Step 2: Run `swift test --filter 'ComparisonAndShareTests|WallpaperAndAudioPolicyTests'` and verify failure**
- [ ] **Step 3: Implement `ComparisonProjection.swift`, `ShareWorkbenchModels.swift`, `WallpaperPolicy.swift`, `BrewFeedbackPolicy.swift`**
- [ ] **Step 4: Run `swift test --filter 'ComparisonAndShareTests|WallpaperAndAudioPolicyTests'` and verify PASS**
- [ ] **Step 5: Commit `feat(presentation): add 5-metric comparison, share/CSV models, wallpaper, and 14-clip audio policies`**

---

### Task 7: Bidirectional Android-Compatible `AppBackupEngine` & 5-Copy Auto-Rotation

**Files:**
- Create: `Sources/HoyiData/AppBackupSpec.swift`
- Create: `Sources/HoyiData/AppBackupEngine.swift`
- Test: `Tests/HoyiDataTests/AppBackupEngineTests.swift`

**Interfaces:**
- Consumes: `StorageSandbox`, `PreferencesStore`, `ShotHistoryStore`, `HoyiDiagnostics` ZIP primitives (or pure zlib/ZIP reader+writer in `HoyiData`), Tasks 1–6.
- Produces:
  - `public enum AppBackupSpec`: exact 11 `coreFiles` (`ai_automatic_shot_review_attempts_v1.json`, `bean_sync_links_v1.json`, `legacy_history.json`, `legacy_curves.json`, etc.), exact 22 `allPreferences` (`4 core + 18 app`), exact exclusion list, `isAllowedArchivePath`, bomb limits (`10_000` entries / `32 MiB` entry / `256 MiB` uncompressed), `autoBackupPrefix = "openhoyi-auto-backup-"`, `autoBackupRetention = 5`.
  - `public actor AppBackupEngine`:
    - `exportBackup(kind: .manual | .auto, appInfo:, to:) async throws -> AppBackupManifest` (bridges `ShotHistoryStore` TSVs into `prefs/shot_history.json`, includes at most 1 active `backgrounds/image-<uuid>.jpg`, excludes all Keychain/BLE/recovery/drafts, writes `manifest.json` first).
    - `inspectBackup(at:) async throws -> AppBackupManifest` (full SHA-256, whitelist, bomb limits, `schemaVersion > 1 -> unsupportedVersion`, pre-validates all `prefs/*.json`).
    - `restoreBackup(from:, isDeviceOperationActive:) async throws -> AppBackupManifest` (blocks during active extraction/control, captures full pre-restore snapshot, atomically restores files + preferences + `ShotHistoryStore` bridge + active wallpaper while clearing omitted backup groups, rolls back to snapshot on any I/O failure without touching Keychain or recovery barriers).
    - `pruneAutoBackups(in:retention:) throws -> [URL]` (prunes ONLY `openhoyi-auto-backup-*.zip` beyond 5 newest; never touches manual backups or unrelated files).
    - `AutoBackupScheduleState` (`daily` / `every_3_days` / `weekly`, `none` / `success` / `failed` / `permissionLost`).

- [ ] **Step 1: Write failing tests in `Tests/HoyiDataTests/AppBackupEngineTests.swift`**
  - Pin **Review Focus #5**: full roundtrip exporting all 11 core files (including emoji `bean_inventory_v1.bin` + `legacy_history.json` + `legacy_curves.json`), shot samples, active wallpaper, and 22 pref groups into ZIP, then restoring into a fresh sandbox and verifying byte-for-byte identity + zero secrets/BLE/recovery/`draft-*.jpg` in ZIP.
  - Pin **Review Focus #5**: reject tampered SHA-256, `../` path traversal, >1 background image, unknown pref file, >32 MiB entry, `schemaVersion = 2`, active extraction block, symlink inside sandbox, and simulated mid-restore write failure verifying full rollback to pre-restore snapshot.
  - Verify 5-copy auto-rotation deletes the oldest `openhoyi-auto-backup-*.zip` when 7 exist while leaving `openhoyi-backup-*.zip` and unrelated user `.zip` files untouched, and `PERMISSION_LOST` halts automatic scheduling until re-authorized.
- [ ] **Step 2: Run `swift test --filter AppBackupEngineTests` and verify failure**
- [ ] **Step 3: Implement `AppBackupSpec.swift` and `AppBackupEngine.swift`**
- [ ] **Step 4: Run full `swift test` and verify 100% pass across all SwiftPM packages**
- [ ] **Step 5: Commit `feat(data): add bidirectional Android-compatible AppBackupEngine with 5-copy rotation and rollback`**

---

## Part M2-B: Bluetooth Sequence Wiring, Universal SwiftUI Workbenches, Media & Dual-Simulator Verification

### Task 8: Wire Custom Curves, Multi-Stage Sequences, Delayed Bean Settlement & Deep Links into `LiveRuntimeBridge` & `AppShellStore`

**Files:**
- Modify: `Sources/HoyiBluetooth/LiveRuntimeBridge.swift`
- Modify: `Sources/HoyiApp/Shell/AppShellStore.swift`
- Modify: `Sources/HoyiApp/HoyiAppMain.swift`
- Test: `Tests/HoyiBluetoothTests/LiveRuntimeBridgeTests.swift` (extend)

**Interfaces:**
- Consumes: Tasks 1–7 (`CurveLibrary`, `CustomCurveStore`, `CurveSequenceStore`, `CurveUsageLedger`, `BeanInventoryStore`, `BeanMetadataStore`, `BeanPreparationStore`, `BrewJournalStore`, `AppBackupEngine`, `BrewFeedbackTracker`, `SequenceExecutionController`).
- Produces:
  - `LiveRuntimeBridge`: wires `customPressureStartPermit`, `customCurveStartPermit`, and `SequenceExecutionController` multi-pour runner (inter-pour `0x11 brewWait` + 90s rest timeout + immediate abort on `UNKNOWN`/disconnect; real hardware BLE execution remains tagged pending physical HOYI verification).
  - `AppShellStore`: unified `CurveLibrary` active selection (`curves.selected` + quick slots `1...5` via `PresetSlots`), Mock & Live multi-stage sequence loop (`mock.startSequencePour`), `BeanPreparationStore` claim/passive-claim/settle/revert lifecycle + `P3_UNCONFIRMED_DOSE` Dynamic Island projection, `BrewJournalStore` + `CurveUsageLedger` recording, `PageBackgroundConfig` state, `BrewFeedbackAudioPlayer` trigger, `AppBackupEngine` state, and `handleIncomingURL(_:)` routing `openhoyi://curve` & xBloom links.

- [ ] **Step 1: Add failing regression tests in `Tests/HoyiBluetoothTests/LiveRuntimeBridgeTests.swift`**
  - Verify `LiveRuntimeBridge` permits validated slot-7 custom pressure/flow & sequence start frames while rejecting invalid/unpermitted frames; verify sequence abort on mid-sequence `UNKNOWN` or disconnect emits zero subsequent start frames.
- [ ] **Step 2: Run `swift test --filter LiveRuntimeBridgeTests` and verify failure**
- [ ] **Step 3: Update `LiveRuntimeBridge.swift`, `AppShellStore.swift`, `HoyiAppMain.swift`**
- [ ] **Step 4: Run `swift test` and `xcodebuild -project OpenHOYI.xcodeproj -scheme OpenHOYI-Mock` and verify 0 errors & 0 Swift warnings**
- [ ] **Step 5: Commit `feat(bluetooth,app): wire custom curves, sequences, bean preparation, and deep-link routing`**

---

### Task 9: Curves/Sequence Editors, 6s Undo Delete, QR/Clipboard/xBloom Import & Curve Share UI

**Files:**
- Modify: `Sources/HoyiApp/Home/CurvesM1PickerView.swift`
- Modify: `Sources/HoyiApp/Home/HomeView.swift`
- Create: `Sources/HoyiApp/Curves/CustomCurveEditorView.swift`
- Create: `Sources/HoyiApp/Curves/CurveSequenceEditorView.swift`
- Create: `Sources/HoyiApp/Curves/CurveImportWorkbenchView.swift`
- Create: `Sources/HoyiApp/Curves/CurveShareWorkbenchView.swift`
- Create: `Sources/HoyiApp/Media/PosterCardRenderer.swift`

**Interfaces:**
- Consumes: Task 8 (`AppShellStore`), `ShareWorkbenchModels`, `XBloomCurveImporter`, `CurveImportRouter`.
- Produces:
  - Unified Curves library (100 factory + custom + 10 presets + user sequences), custom-only & sort (`RECENT`/`MOST_USED`) filters, 6s undo bar for soft-deleted curves/sequences, quick-slot binding (`PresetSlots`).
  - Pressure & Flow (schema 3) 1..4 stage curve editor with live sparkline preview & strict validation feedback.
  - `AUTO_POUR` & `CUSTOM_GROUP` sequence editor with high-pressure (>2.0 bar) channeling warning & timeline preview.
  - Import workbench: camera QR scanner (`AVCaptureSession` + `Vision` `VNDetectBarcodesRequest`), photo library QR decode (<=2048px), clipboard/paste input, xBloom async preview & conflict "Save Copy" flow.
  - `PosterCardRenderer`: CoreGraphics 1080px Porcelain/Obsidian off-screen renderer for both `CurveShare` and `ShotShare` with CoreImage QR code (`ECC = L`, crisp integer modules) + passphrase/note copy + PNG `ShareLink`.

- [ ] **Step 1: Implement `PosterCardRenderer.swift`, `CustomCurveEditorView.swift`, `CurveSequenceEditorView.swift`, `CurveImportWorkbenchView.swift`, `CurveShareWorkbenchView.swift` and upgrade `CurvesM1PickerView.swift` + `HomeView.swift`**
- [ ] **Step 2: Run `xcodegen generate` and build BOTH `HoyiApp` (Debug) and `OpenHOYI-Mock` (Mock) via `xcodebuild` for iOS Simulator — verify 0 Swift errors & 0 Swift warnings**
- [ ] **Step 3: Commit `feat(app): add custom curve & sequence editors, QR/xBloom importer, and CurveShare poster workbench`**

---

### Task 10: Bean Inventory (`BEANS` Tab), Today Menu, Brew Review, Dual-Shot 5-Metric Comparison & ShotShare/CSV Workbench

**Files:**
- Create: `Sources/HoyiApp/Beans/BeansWorkbenchView.swift`
- Create: `Sources/HoyiApp/Beans/BeanEditorSheets.swift`
- Create: `Sources/HoyiApp/History/DualShotComparisonView.swift`
- Create: `Sources/HoyiApp/History/ShotShareWorkbenchView.swift`
- Modify: `Sources/HoyiApp/History/HistoryListAndDetailView.swift`
- Modify: `Sources/HoyiApp/Shell/AdaptiveRootShell.swift` (replace `GenericTabPlaceholderView` for `.beans` with `BeansWorkbenchView`)

**Interfaces:**
- Consumes: Task 8 (`AppShellStore`), Task 6 (`ComparisonProjection`, `ShareWorkbenchModels`), Task 9 (`PosterCardRenderer`).
- Produces:
  - `BeansWorkbenchView` + `BeanEditorSheets`: two-pane (`>=840pt`) / single-pane responsive bean inventory, resting/peak/decline phase & per-cup cost badges, Today Bean Menu filter/curation, add batch / adjust stock / edit v3 metadata, one-tap prepare dose (delayed deduction), and revert settled shot.
  - `HistoryListAndDetailView` upgrades: inline `BrewJournal` tasting notes editor (7 quick flavor chips, 3-tier quick rating 1/3/5 preserving synced 2/4, grind/expectation/next adjustment), one-tap bean revert, "Compare with…" trigger, and "Share Poster / Export CSV" triggers.
  - `DualShotComparisonView`: exact 5 stacked comparison `Canvas` charts (`PRESSURE`/`WATER`/`TEMPERATURE`/`WEIGHT`/`YIELD`, A solid vs B dashed), interactive zero-interpolation scrub bar (`"—"` when unavailable), and 4-metric delta strip displaying `NET_SEGMENTS` explanation cleanly.
  - `ShotShareWorkbenchView`: Porcelain/Obsidian 1080px live poster preview, persisted toggles (`shot_share_workbench`), shop signature (`<=32` chars), structured tasting note clipboard copy, PNG share, and 6-column raw sample CSV export (`openhoyi-shot-YYYY-MM-DD.csv`).

- [ ] **Step 1: Implement `BeansWorkbenchView.swift`, `BeanEditorSheets.swift`, `DualShotComparisonView.swift`, `ShotShareWorkbenchView.swift`, and wire into `HistoryListAndDetailView.swift` & `AdaptiveRootShell.swift`**
- [ ] **Step 2: Run `xcodegen generate` and build BOTH `HoyiApp` (Debug) and `OpenHOYI-Mock` (Mock) via `xcodebuild` — verify 0 Swift errors & 0 Swift warnings**
- [ ] **Step 3: Commit `feat(app): add Beans workbench, BrewJournal review, 5-metric comparison, and ShotShare/CSV export`**

---

### Task 11: Cross-Pane Aligned Wallpaper, 14-Clip Audio Feedback, External 5-Copy Backup UI & Dual-Simulator Verification

**Files:**
- Create: `Sources/HoyiApp/Media/WallpaperImageNormalizer.swift`
- Create: `Sources/HoyiApp/Media/BrewFeedbackAudioPlayer.swift`
- Create: `Sources/HoyiApp/Devices/BackupFolderCoordinator.swift`
- Modify: `Sources/HoyiApp/Shell/AdaptiveRootShell.swift` (window-coordinate `WallpaperBackdropLayer` + solid/frosted readability backing + `photoWallpaper` flag to `ExtractionDynamicIslandView`)
- Modify: `Sources/HoyiApp/Devices/AppSettingsM1View.swift` (Wallpaper picker & `68..90%` mask slider, Brew Feedback toggle & Bravo preview button, Manual Backup/Restore & External Auto-Backup 5-copy folder UI with persistent `PERMISSION_LOST` banner)
- Modify: `UITests/HoyiAppUITests/HoyiAppSimulatorSmokeTests.swift` (add M2 Mock E2E test covering custom curve/sequence + 6s undo, bean batch + delayed deduct + revert, dual-shot comparison, poster/CSV export, wallpaper + solid readability, audio preview, and backup/restore roundtrip)

**Interfaces:**
- Consumes: Task 6 (`WallpaperPolicy`, `BrewFeedbackPolicy`), Task 7 (`AppBackupEngine`), Task 8 (`AppShellStore`).
- Produces:
  - `WallpaperImageNormalizer`: ImageIO EXIF-orientation bake + `#DCDCDC` alpha flatten + `<=2048px`/`<=4MP` JPEG Q88 EXIF-stripped write (`draft-<uuid>.jpg` → atomic move `image-<uuid>.jpg` + rollback on pref failure, symlink rejection).
  - `BrewFeedbackAudioPlayer`: `AVAudioSession` `.ambient`/`.duckOthers`, 2-clip serial `[intro, voice]` queue with request token & `clipIndex` guard, immediate stop on interruption (never plays clip 2), single fallback to clip 2 on intro decode failure.
  - `BackupFolderCoordinator`: `UIDocumentPickerViewController(forOpeningContentTypes: [.folder])`, Security-Scoped Bookmark persistence (outside backup ZIP), `NSFileCoordinator` atomic write & 5-copy auto-rotation, `PERMISSION_LOST` detection.

- [ ] **Step 1: Implement `WallpaperImageNormalizer.swift`, `BrewFeedbackAudioPlayer.swift`, `BackupFolderCoordinator.swift`, and integrate into `AdaptiveRootShell.swift` & `AppSettingsM1View.swift`**
- [ ] **Step 2: Extend `UITests/HoyiAppUITests/HoyiAppSimulatorSmokeTests.swift` with M2 Mock E2E verification test & screenshot captures**
- [ ] **Step 3: Run full verification gate across BOTH simulators & CLI:**
  - `swift test` (0 warnings, 100% pass)
  - `python3 -m unittest discover -s scripts -p 'test_*.py' -v` (5/5 pass)
  - `xcodegen generate && plutil -lint Config/Info.plist && git diff --exit-code Config/Info.plist`
  - `xcodebuild build` for `HoyiApp` (Debug) & `OpenHOYI-Mock` (Mock) (0 Swift warnings)
  - `xcodebuild test -scheme OpenHOYI-Mock` on **iPad Pro 13-inch (M5)** AND **iPhone 18 Pro Max** (portrait/landscape × EN/ZH × `1.1×` × wallpaper, plus visual QA screenshot inspection)
  - `openspec validate --all --strict --no-interactive` (0 errors, 0 warnings)
  - `python3 scripts/audit_public_safety.py` (`PUBLIC_SAFETY_AUDIT_OK: 0 findings`)
- [ ] **Step 4: Commit M2 implementation, mark `openspec/changes/m2-daily-driver/tasks.md` complete, archive via `openspec archive m2-daily-driver --yes`, validate `openspec validate --archived --strict --no-interactive`, and re-run `python3 scripts/audit_public_safety.py`**

---

## Verification Boundary Statement
- **Unit Tests (`swift test`)**: Verifies all M2 binary/JSON/ZIP codecs, MUTF-8/UTF-16 SHA-256 parity, zero-SSRF xBloom parsing, delayed bean deduction classifier, 5-metric zero-interpolation comparison, CSV export, wallpaper/audio policies, and `LiveRuntimeBridge` custom/sequence dispatch gates.
- **Mock Simulator E2E (`xcodebuild test` on iPad Pro 13-inch & iPhone 18 Pro Max)**: Verifies full Universal UI, `live/` vs `mock-sandbox/` physical isolation, CoreGraphics posters, wallpaper cross-pane alignment, and local/backup roundtrips.
- **Pending Real-Hardware Verification (待真机验收)**: Physical BLE execution of slot-7 custom curves and multi-stage sequences on a real HOYI machine, real camera Vision QR scanning, physical speaker audio ducking during live brew, and real iCloud Drive / "On My iPad" folder Security-Scoped Bookmark persistence across OS restarts.
