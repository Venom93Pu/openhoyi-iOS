# m2-daily-driver Specification

## Purpose
定义 OpenHOYI iOS / iPadOS 日常主力版（M2）的自定义曲线与多段序列编排、零 SSRF xBloom 导入、MUTF-8 二进制豆仓账本与延迟扣减、零插值双杯五指标对比、Porcelain/Obsidian 全彩海报与 CSV 导出、跨栏对齐壁纸、14 音频语音反馈及 Android 双向兼容全量备份契约。

## ADDED Requirements

### Requirement: Custom Curves, Preset Sequences, and Guarded Execution
The system SHALL persist custom curves in `custom_curves_v1.json` (UTF-16 canonical SHA-256, 6s undo soft-delete) and sequences in `curve_sequences_v1.json` alongside 10 read-only presets, and MUST compile executable slot-7 profiles through `CustomCurveStartPolicy`, `CustomPressureStartPolicy`, and `CustomCurveFirmwarePolicy`.

#### Scenario: Soft delete archives active curve and 6s undo restores slot bindings
- **WHEN** the user deletes a non-active `draft-<uuid>` curve bound to quick slots `1..5` and triggers undo within 6 seconds
- **THEN** the curve is removed from live lists while preserving historical names, quick-slot `clearedBindings` are recorded atomically, and undo restores the curve and unaffected slot bindings without mutating `live/` during Mock mode

#### Scenario: Sequence execution aborts remaining pours on UNKNOWN or disconnect
- **WHEN** a multi-stage `AUTO_POUR` or `CUSTOM_GROUP` sequence encounters `OUTCOME_UNKNOWN`, inter-pour disconnect, or 90s rest timeout
- **THEN** subsequent pours MUST immediately halt with zero auto-retry, while real BLE sequence dispatch remains explicitly marked pending real-hardware verification until tested on a physical HOYI machine

### Requirement: Curve Sharing, QR/Clipboard Import, and Zero-SSRF xBloom Import
The system SHALL decode `openhoyi://curve`, `https://boolean93.github.io/openhoyi/curve/#...`, JSON, QR codes, and xBloom links; xBloom network fetches MUST ONLY call the 3 hardcoded HTTPS xBloom API endpoints with HTTP redirects disabled, 8s timeout, and 1 MiB response cap.

#### Scenario: xBloom link resolves without SSRF or redirect following
- **WHEN** the user pastes or scans an xBloom recipe link (`share-h5.xbloom.com`, `share-h5.xbloomcoffee.cn`, or `collective.xbloom.com/recipe/<id>`)
- **THEN** the importer extracts only the share/community ID and region, calls only the whitelisted HTTPS API with redirects disabled, rejects tea recipes or out-of-range temperatures (`<80°C`, `>105°C`, or span `>5°C`), and maps valid 1..10 pours into a `DecodedCurveShare`

### Requirement: Byte-Compatible Bean Inventory Ledger and Metadata Sidecar
The system SHALL store bean stock in `bean_inventory_v1.bin` using Big-Endian Java Modified UTF-8 (`MUTF-8`), magic `0x484F5949`, v1/v2 decode (v2 write), idempotent `eventId`, and trailing SHA-256 verification, paired with `bean_metadata_v1.json` (schema 1..3 UTF-16 canonical SHA-256) for resting/peak phases and per-cup cost.

#### Scenario: Emoji bean names and v1/v2 records roundtrip cleanly across Android and iOS
- **WHEN** a bean batch containing supplementary-plane emoji (e.g. `U+1FAD8`) is added, consumed, or loaded from an Android v1/v2 `bean_inventory_v1.bin`
- **THEN** `MUTF-8` encoding and trailing SHA-256 match byte-for-byte, duplicate `eventId` with identical parameters is idempotent, mismatched parameters or corrupted bytes throw without overwriting the file, and `peakDays` is evaluated from roast date

### Requirement: Delayed Bean Deduction, Passive Auto-Claim, and Recovery
The system SHALL persist pending dose intent in `bean_preparation_v1.json` without deducting inventory on preparation, settle deductions only after confirmed `ENDED` real extractions (filtering short rinses and backflushes), auto-claim passive physical-lever shots within 2 hours (`7_200_000ms`), and support idempotent revert (`shot-revert:<shotId>`).

#### Scenario: Backflush or non-ended shot releases prepared dose without deducting stock
- **WHEN** a prepared dose is claimed by a shot that ends as `UNKNOWN`, a `<12s` manual rinse, or a high-pressure low-water backflush
- **THEN** `BeanInventory` is NOT deducted, the dose claim is released back to ready-for-brew state, and only verified extractions deduct stock once using idempotent event ID `shot-dose:<shotId>`

### Requirement: Brew Journal Review and Zero-Interpolation Dual-Shot Comparison
The system SHALL persist shot tasting notes in `brew_journal_v1.json` (schema 1..5 UTF-16 canonical SHA-256) and render dual-shot comparison across exactly 5 metrics (`PRESSURE`, `WATER`, `TEMPERATURE`, `WEIGHT`, `YIELD`, excluding `FLOW`) using strictly measured timestamps with zero interpolation and rejecting cross-segment net weight deltas (`NET_SEGMENTS`).

#### Scenario: Dual-shot comparison blocks cross-segment net liquid weight diff
- **WHEN** two ended shots are compared where either shot has any sample with `beverageSegmentId > 0` or a sampling gap exceeding `1500ms`
- **THEN** the chart breaks across gaps without interpolating values, scrub readouts show `—` outside `300ms` edge tolerance, and the net-weight delta tile reports `NET_SEGMENTS` unavailable instead of subtracting across coordinate resets

### Requirement: Porcelain and Obsidian Poster Workbench and Raw Sample CSV Export
The system SHALL render 1080px-wide Porcelain and Obsidian full-color `ShotShare` and `CurveShare` posters off-screen with optional QR codes and structured tasting-note text copy, and SHALL export 6-column POSIX-formatted UTF-8 raw sample CSVs (`elapsed_s,pressure_bar,water_flow_ml_s,weight_g,scale_flow_g_s,temperature_c`).

#### Scenario: Poster preferences persist and CSV outputs empty cells for missing telemetry
- **WHEN** the user exports a shot poster and raw sample CSV from History or Share Workbench
- **THEN** `shot_share_workbench` / `curve_share_workbench` preferences persist toggles, Porcelain/Obsidian palettes render independently of thermal print canvas, and missing scale or out-of-range temperature values serialize as empty CSV fields

### Requirement: Cross-Pane Aligned Wallpaper and 14-Clip Brew Feedback Audio
The system SHALL support `page_background` (`solid`, `mist`, `slate`, `photo:<uuid>` with strength `10..32%`), normalize imported photos to EXIF-stripped JPEG (`<=2048px`, `<=4MP`) under `page-backgrounds/`, align photo wallpaper seamlessly across navigation rail and panes with solid-surface protection for dials/charts/inputs/alerts, and play 14-clip extraction-complete audio (`brew_feedback.enabled` default `false`) strictly once per qualifying ended shot.

#### Scenario: Photo wallpaper keeps metrics readable and audio respects safety/interrupt gates
- **WHEN** photo wallpaper is enabled at `32%` strength or a qualifying ended shot finishes with `brew_feedback.enabled == true`
- **THEN** dials, charts, text inputs, and alerts retain opaque/frosted readability backing with zero cross-pane seam, audio plays `[intro, voice]` (`1.mp3`/`2.mp3` + tier clip for `rate <= 1.5`, `1.5 < rate <= 2.2`, `> 2.2` mL/s) under `.duckOthers`, and an audio interruption halts clip 2 immediately

### Requirement: Bidirectional Android-Compatible ZIP Backup and External 5-Copy Rotation
The system SHALL export and restore `openhoyi-app-backup` (`schemaVersion = 1`) ZIP archives containing `manifest.json` (SHA-256 table), the 11 whitelisted core files (including lossless passthrough of `legacy_history.json`, `legacy_curves.json`, `bean_sync_links_v1.json`, `ai_automatic_shot_review_attempts_v1.json`), shot samples, active wallpaper, and 22 preference groups (bridging `ShotHistoryStore` ↔ `prefs/shot_history.json`), while strictly excluding all credentials/BLE bindings/recovery markers and enforcing 10,000-entry / 32 MiB / 256 MiB limits plus external-folder 5-copy auto-rotation with `PERMISSION_LOST` detection.

#### Scenario: Cross-platform restore rolls back atomically on corruption and never leaks secrets
- **WHEN** restoring a backup ZIP with tampered SHA-256, path traversal (`../`), >32 MiB entry, or revoked external folder bookmark
- **THEN** invalid archives are rejected before modifying live data (or rolled back atomically to snapshot on I/O failure), Keychain passwords and recovery barriers remain untouched, auto-rotation prunes only `openhoyi-auto-backup-*.zip` beyond 5 copies, and bookmark loss marks `PERMISSION_LOST`

### Requirement: Universal M2 Responsive Layout and Verification Boundaries
All new M2 views (Curves/Sequence Editor, Bean Inventory & Today Menu, Dual-Shot Comparison, Share Workbench, Wallpaper & Backup Settings) SHALL remain inside the single Universal App Target (`TARGETED_DEVICE_FAMILY=1,2`), preserve `>= 48×48pt` tap targets, independent 3-tier font scaling (`0.9x`/`1.0x`/`1.1x`), and iPad + iPhone 18 Pro Max (`440×956pt` / `956×440pt`) safe-area compliance, with unit tests, Mock simulator E2E, and real hardware verification explicitly distinguished.

#### Scenario: M2 workflows pass Universal simulator verification without degrading M1 invariants
- **WHEN** M2 Mock workflows run on iPad Pro 13-inch and iPhone 18 Pro Max simulators across portrait/landscape, EN/ZH, and `1.1×` font scale
- **THEN** all M2 flows complete without clipping, keyboard layout thrashing, or `live/` sandbox contamination, while real-hardware BLE custom-curve/sequence execution stays explicitly flagged pending physical HOYI verification
