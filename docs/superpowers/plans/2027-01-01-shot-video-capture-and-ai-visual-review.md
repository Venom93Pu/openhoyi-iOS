# Shot Video Capture & AI Visual Review Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Add multi-source bottomless-portafilter extraction video capture (local iPhone/iPad/USB-C UVC, iPad ↔ iPhone LAN Companion via open `Shot Camera v1`, and future ESP32/Raspberry Pi open dev cameras), curve-synced History playback, and telemetry-aligned AI visual review across all four native LLM protocols.

**Architecture:** `HoyiData` owns sandbox-isolated backup-excluded video storage (`<root>/shot_media/`), rolling eviction (`30` clips / `1 GiB`), and 30-day orphan reconciliation against `ShotHistoryStore`. `HoyiNetwork` implements the open `OpenHOYI Shot Camera v1` HTTP server/client (`_openhoyi-cam._tcp`, `SyncSigner` HMAC headers, `409 COMPANION_INACTIVE` camera privacy lock, RTT midpoint calibration, `1.5 MiB` `Range` downloads, and `snapshot_bridge` polling). `HoyiAI` provides deterministic telemetry-aligned keyframe planning (skipping out-of-range anchors, uniform `V+XX.Xs` fallback when uncalibrated), 3×3 EXIF-stripped `<= 1 MiB` contact sheet rendering, `modelId`-aware vision gating, and Keychain Grant v2 privacy controls for opt-in visual auto-review; `HoyiApp` wires fire-and-forget extraction capture, iPhone full-screen Companion mode (pausing local BLE auto-reconnect), bidirectional History curve↔video playback, and HOYI.AI auto-staging.

**Tech Stack:** Swift 6.0 (strict concurrency), SwiftUI + UIKit (`HorizontalChartScrubOverlay`), `AVFoundation` (`AVCaptureSession`, `AVAssetWriter`, `AVAssetImageGenerator`, `AVPlayer`), `Network.framework` (`NWListener` / `NWBrowser`), `CryptoKit`, `ImageIO` / `CoreGraphics`, XcodeGen (`project.yml`), OpenSpec CLI, SwiftPM (`swift test`), XCUITest.

**Spec:** `docs/superpowers/specs/2027-01-01-shot-video-capture-and-ai-visual-review-design.md`

## Global Constraints

- **Platform & Single Target:** iOS / iPadOS `17.0+`, Swift 6 strict concurrency, single Universal target (`TARGETED_DEVICE_FAMILY = "1,2"`), zero extra targets/extensions/paid entitlements. SwiftPM library targets (`HoyiData`, `HoyiNetwork`, `HoyiAI`) MUST compile and pass `swift test` on macOS 14+ as well as iOS 17+.
- **Info.plist Permissions:** Reuse `NSCameraUsageDescription`, `NSLocalNetworkUsageDescription`, `NSAllowsLocalNetworking = true`, `NSPhotoLibraryAddUsageDescription`; add ONLY `_openhoyi-cam._tcp` to `NSBonjourServices`. Zero audio recording and zero `NSMicrophoneUsageDescription`.
- **Hardware & BLE Safety:** `ShotCaptureCoordinator` and `AppAiCoordinator` MUST hold zero BLE write handles (`GattQueue` / `ExtractionController`). Camera errors, permission denials, LAN drops, or transfer failures MUST NEVER block or delay extraction start/stop, emergency stop, `PostStopDripObserver`, or `ShotHistoryStore` persistence.
- **Sandbox & Backup Isolation:** Media lives strictly under `<sandbox>/shot_media/` (`live/` vs `mock-sandbox/`), POSIX `0o700`, `URLResourceValues.isExcludedFromBackup = true`, excluded from `AppBackupSpec`, `CloudDriveSyncSpec`, and `LanFullSyncPathValidator`. Mock mode MUST NEVER access `live/` storage or real LAN cameras.
- **AI Wire & Security Invariants:** All visual attachments MUST pass `AiAttachmentImages.processImage` (EXIF/GPS/XMP stripped, opaque sRGB JPEG, `<= 1 MiB`), stay within `AiAttachmentPolicy.maxAttachmentsPerTurn = 3`, and obey `AiModelPolicy.supportsVision(for:modelId:)`. Credentials live strictly in `CredentialVault` (Keychain in `.live`, in-memory in `.mock`), never in logs/QR/backups.
- **UI & Stack Safety:** Touch targets `>= 48×48pt`; shallow SwiftUI type trees with `.hoyiTypeBoundary()` (Release arm64 audit `DEMANGLE_BAILOUTS = 0`, `MAX_DEMANGLED < 12,000`); horizontal chart scrubbing uses UIKit `HorizontalChartScrubOverlay` (never SwiftUI `.simultaneousGesture(DragGesture)`); natural Chinese/English user copy with zero internal jargon; run `xcodegen generate` after adding/moving files under `Sources/HoyiApp/` or `UITests/HoyiAppUITests/`.
- **Public Safety & OpenSpec Gate:** Zero local absolute machine paths or private/company tokens in any file; run `openspec validate --all --strict --no-interactive` and `python3 scripts/audit_public_safety.py` before finishing.

## Review Focus

1. **Back-to-back shot started during the 2.5s–8s post-stop drip tail:** Starting Shot B while Shot A is still finishing its post-stop tail must immediately finalize/truncate Shot A's clip and start Shot B with its own `shotId`, never dropping Shot B or corrupting Shot A's file (pinned in Task 7: `testBackToBackShotDuringPostStopTailTruncatesPreviousAndStartsNext`).
2. **Companion iPhone exited full-screen Companion view while an interrupted clip is still pending transfer:** Requests to `/v1/camera/snapshot`, `/v1/camera/start`, and `/v1/camera/stop` MUST fail closed with `409 COMPANION_INACTIVE` while `GET /v1/camera/info`, `GET /v1/camera/clip/{clipId}`, and `DELETE /v1/camera/clip/{clipId}` continue succeeding while the app is foregrounded (pinned in Task 4: `testCompanionInactiveBlocksCaptureButAllowsPendingClipDownload`).
3. **Remote start delay or early clip truncation pushes `firstDripSeconds` or `peakChannelSpikeSeconds` outside `[0, clipDurationMs]`:** `ShotVideoKeyframePlanner` MUST skip out-of-range telemetry anchors rather than clamping them to frame 0 or end frame with false timestamps/`[!]` badges, and backfill uniformly within the valid overlap interval (pinned in Task 5: `testCalibratedPlannerSkipsOutOfRangeAnchorsNeverClamps`).
4. **User enables opt-in visual auto-review for local Ollama, then switches `shotReviewProfileId`, edits `baseURL`, or rotates the API key:** `ShotReviewPreferences` Grant v2 MUST automatically reset `visualAuthorized` to `false` so real camera frames are never silently uploaded to a new cloud endpoint (pinned in Task 6: `testVisualAutoReviewAutoResetsOnBaseUrlOrProfileChange`).
5. **Pinned clips reach the configured `maxTotalBytes` (1 GiB), OR 30 days elapse and `ShotHistoryStore` trims a pinned shot:** `ShotMediaStore` MUST refuse new pins that exceed the byte cap (`pinBudgetExceeded`) and MUST reclaim expired pinned clips during `reconcile(survivingShotIds:)` so zero orphan `.mp4` files leak on disk (pinned in Task 2: `testPinBudgetGuardAndOrphanPinnedReconciliation`).

---

### Task 1: OpenSpec Change Scaffold & Delta Specifications

**Files:**
- Create: `openspec/changes/shot-video-capture-and-ai-visual-review/proposal.md`
- Create: `openspec/changes/shot-video-capture-and-ai-visual-review/design.md`
- Create: `openspec/changes/shot-video-capture-and-ai-visual-review/specs/shot-video-capture-and-ai-review/spec.md`
- Create: `openspec/changes/shot-video-capture-and-ai-visual-review/specs/m5b-hoyi-ai-advisor/spec.md`
- Create: `openspec/changes/shot-video-capture-and-ai-visual-review/tasks.md`

**Interfaces:**
- Consumes: `docs/superpowers/specs/2027-01-01-shot-video-capture-and-ai-visual-review-design.md`, `openspec/specs/m5b-hoyi-ai-advisor/spec.md`
- Produces: Validated OpenSpec change `shot-video-capture-and-ai-visual-review` gating all code tasks below.

- [x] **Step 1: Scaffold the OpenSpec change via CLI**

Run: `openspec new change "shot-video-capture-and-ai-visual-review"`
Expected: Exit 0, creates `openspec/changes/shot-video-capture-and-ai-visual-review/.openspec.yaml`.

- [x] **Step 2: Author `proposal.md`, `design.md`, delta `spec.md` files, and `tasks.md`**

Follow `openspec/config.yaml` rules: every Requirement concise `<= 500` chars with `SHALL`/`MUST` and at least one `#### Scenario:`.
- `specs/shot-video-capture-and-ai-review/spec.md` MUST cover:
  1. Unified `ShotCameraSource` (Local/UVC, iPhone Companion, Open Dev Camera + `snapshot_bridge`), zero BLE control interference, silent video-only.
  2. `OpenHOYI Shot Camera v1` HTTP protocol (`_openhoyi-cam._tcp`, `SyncSigner` headers, `bt`/`app` TXT isolation, `409 COMPANION_INACTIVE` lock, BLE auto-reconnect pause in Companion mode, RTT calibration).
  3. Sandbox-isolated backup-excluded `ShotMediaStore` (`30` clips / `1 GiB` rolling eviction, pinned budget guard, 30-day `ShotHistoryStore` orphan reconciliation).
  4. History bidirectional curve↔video playback (`HorizontalChartScrubOverlay` ↔ `AVPlayer` with `0.5×`/`1×` and `±0.5s` manual offset nudge).
  5. Telemetry-aligned 3×3 keyframe contact sheet (skipping out-of-range anchors, uniform `V+XX.Xs` uncalibrated fallback) and HOYI.AI deep review auto-staging.
- `specs/m5b-hoyi-ai-advisor/spec.md` MUST declare MODIFIED requirements for:
  1. `ShotReviewPreferences` Keychain Grant v2 (`visualAuthorized` default `false`, explicit confirmation, auto-reset on `profileId` / `baseURL` / `credentialEpoch` change).
  2. `AiWireJSON.ensureVisionAllowed` checking effective `request.modelId` (enabling `deepseek-flash` auto-review when chat uses `deepseek-v4-pro`).

- [x] **Step 3: Validate OpenSpec strictly**

Run: `openspec validate --all --strict --no-interactive`
Expected: PASS with 0 errors and 0 warnings.

- [x] **Step 4: Commit OpenSpec scaffolding**

```bash
git add openspec/changes/shot-video-capture-and-ai-visual-review docs/superpowers/specs/2027-01-01-shot-video-capture-and-ai-visual-review-design.md docs/superpowers/plans/2027-01-01-shot-video-capture-and-ai-visual-review.md
git commit -m "docs(openspec): propose shot video capture and AI visual review"
```

---

### Task 2: `HoyiData` Media Sandbox, `ShotMediaStore`, Rolling Cache & Orphan Reconciliation

**Files:**
- Modify: `Sources/HoyiData/StorageSandbox.swift:28-92`
- Create: `Sources/HoyiData/ShotMedia/ShotMediaModels.swift`
- Create: `Sources/HoyiData/ShotMedia/ShotMediaStore.swift`
- Test: `Tests/HoyiDataTests/ShotMediaStoreTests.swift`

**Interfaces:**
- Consumes: `StorageSandbox`, `DurableFileStore`, `ShotHistoryStore.isValidShotId(_:)`, `AppBackupSpec`, `LanFullSyncPathValidator`
- Produces:
  - `StorageSandbox.shotMediaDirectory: URL` (`<root>/shot_media/`, POSIX `0o700`, `isExcludedFromBackup = true`)
  - `ShotCameraSourceKind`, `ShotMediaCalibrationState`, `ShotMediaTransferState`, `ShotMediaQuota`, `ShotMediaRecord`, `ShotMediaStoreError`
  - `public actor ShotMediaStore` with:
    - `init(sandbox: StorageSandbox, quota: ShotMediaQuota = .default)`
    - `func record(forShotId shotId: String) async -> ShotMediaRecord?`
    - `func allRecords() async -> [ShotMediaRecord]`
    - `func videoFileURL(forShotId shotId: String) -> URL?`
    - `func keyframeSheetURL(forShotId shotId: String) -> URL?`
    - `func keyframeDetailURL(forShotId shotId: String, index: Int) -> URL?`
    - `func saveClip(record: ShotMediaRecord, sourceVideoURL: URL) async throws -> ShotMediaRecord`
    - `func savePendingRecord(_ record: ShotMediaRecord) async throws -> ShotMediaRecord`
    - `func setPinned(_ pinned: Bool, forShotId shotId: String) async throws -> ShotMediaRecord`
    - `func updateManualOffset(adjustMs: Int64, markCalibrated: Bool, forShotId shotId: String) async throws -> ShotMediaRecord`
    - `func deleteMedia(forShotId shotId: String) async throws`
    - `func pruneUnpinnedNow() async throws -> Int`
    - `func updateQuota(_ quota: ShotMediaQuota) async throws`
    - `func reconcile(survivingShotIds: Set<String>) async throws -> Int`
    - `func storageUsage() async -> ShotMediaStorageUsage`

- [x] **Step 1: Write failing tests in `Tests/HoyiDataTests/ShotMediaStoreTests.swift`**

```swift
import Foundation
import Testing
@testable import HoyiData

@Suite("ShotMediaStore")
struct ShotMediaStoreTests {
    @Test("Sandbox prepares shot_media with 0o700 and backup exclusion")
    func testSandboxBackupExclusionAndIsolation() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let live = StorageSandbox(mode: .live, baseDirectory: base)
        let mock = StorageSandbox(mode: .mock, baseDirectory: base)
        try live.prepareDirectories()
        try mock.prepareDirectories()
        #expect(live.shotMediaDirectory.path != mock.shotMediaDirectory.path)
        let values = try live.shotMediaDirectory.resourceValues(forKeys: [.isExcludedFromBackupKey])
        #expect(values.isExcludedFromBackup == true)
        #expect(LanFullSyncPathValidator.isAllowed("shot_media/shot_1.mp4") == false)
    }

    @Test("Rolling cache evicts oldest unpinned clips beyond count and byte quota")
    func testRollingEvictionCountAndBytes() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let sandbox = StorageSandbox(mode: .live, baseDirectory: base)
        try sandbox.prepareDirectories()
        let store = ShotMediaStore(sandbox: sandbox, quota: ShotMediaQuota(maxClipCount: 2, maxTotalBytes: 2_000))
        // Save 3 clips of 800 bytes each -> oldest unpinned evicted, newest 2 remain
        for i in 1...3 {
            let tmp = base.appendingPathComponent("clip\(i).mp4")
            try Data(repeating: UInt8(i), count: 800).write(to: tmp)
            _ = try await store.saveClip(
                record: ShotMediaRecord.fixture(shotId: "shot_\(i)", createdAtMs: Int64(i * 1000), sizeBytes: 800),
                sourceVideoURL: tmp
            )
        }
        let ids = await store.allRecords().map(\.shotId)
        #expect(ids == ["shot_3", "shot_2"])
        #expect(await store.record(forShotId: "shot_1") == nil)
    }

    @Test("Review Focus #5: Pin budget guard rejects overflow and orphan reconciliation reclaims expired pinned clips")
    func testPinBudgetGuardAndOrphanPinnedReconciliation() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let sandbox = StorageSandbox(mode: .live, baseDirectory: base)
        try sandbox.prepareDirectories()
        let store = ShotMediaStore(sandbox: sandbox, quota: ShotMediaQuota(maxClipCount: 10, maxTotalBytes: 1_500))
        let tmp1 = base.appendingPathComponent("a.mp4")
        let tmp2 = base.appendingPathComponent("b.mp4")
        try Data(repeating: 1, count: 900).write(to: tmp1)
        try Data(repeating: 2, count: 900).write(to: tmp2)
        _ = try await store.saveClip(record: .fixture(shotId: "shot_a", createdAtMs: 1000, sizeBytes: 900), sourceVideoURL: tmp1)
        _ = try await store.setPinned(true, forShotId: "shot_a")
        _ = try await store.saveClip(record: .fixture(shotId: "shot_b", createdAtMs: 2000, sizeBytes: 900), sourceVideoURL: tmp2)
        await #expect(throws: ShotMediaStoreError.pinBudgetExceeded) {
            try await store.setPinned(true, forShotId: "shot_b")
        }
        // Reconcile after 30-day ShotHistoryStore trim drops shot_a -> pinned orphan MUST be reclaimed
        let removed = try await store.reconcile(survivingShotIds: ["shot_b"])
        #expect(removed == 1)
        #expect(await store.record(forShotId: "shot_a") == nil)
        #expect(FileManager.default.fileExists(atPath: sandbox.shotMediaDirectory.appendingPathComponent("shot_a.mp4").path) == false)
    }
}
```

- [x] **Step 2: Run test to verify failure**

Run: `swift test --filter ShotMediaStoreTests`
Expected: FAIL with missing `shotMediaDirectory` / `ShotMediaStore`.

- [x] **Step 3: Implement `StorageSandbox.shotMediaDirectory`, `ShotMediaModels.swift`, and `ShotMediaStore.swift`**

- In `Sources/HoyiData/StorageSandbox.swift`: add `public var shotMediaDirectory: URL { rootDirectory.appendingPathComponent("shot_media", isDirectory: true) }`, append to `allSubdirectories`, and call `try hardenBackupExcludedDirectory(shotMediaDirectory)` inside `prepareDirectories`.
- In `Sources/HoyiData/ShotMedia/ShotMediaModels.swift`: define `Codable, Equatable, Sendable` models matching Spec §5.4 (`ShotCameraSourceKind`, `ShotMediaCalibrationState` with `.calibrated`/`.uncalibrated`, `ShotMediaTransferState` with `.ready`/`.pendingDownload`/`.failed`, `ShotMediaQuota` defaulting to `maxClipCount: 30, maxTotalBytes: 1_073_741_824`, `ShotMediaRecord`, `ShotMediaStorageUsage`, `ShotMediaStoreError` including `.invalidShotId`, `.notFound`, `.pinBudgetExceeded`, `.ioFailed`).
- In `Sources/HoyiData/ShotMedia/ShotMediaStore.swift`: enforce `ShotHistoryStore.isValidShotId(shotId)` and symlink rejection on all paths; write `<shotId>.media.json` atomically via `DurableFileStore.writeAtomicDurable`; copy/move `.mp4` atomically, compute actual file size & SHA-256 if needed; evict oldest unpinned clips when count or total bytes exceed quota; on `setPinned(true, ...)`, reject with `.pinBudgetExceeded` if `pinnedBytes + targetBytes > quota.maxTotalBytes`; on `updateManualOffset`, persist `manualOffsetAdjustMs`, invalidate cached `keyframes/<shotId>-*.jpg`, and set `calibrationState = .calibrated` when `markCalibrated == true`; on `reconcile(survivingShotIds:)`, remove any `<shotId>.mp4`, `<shotId>.media.json`, and `keyframes/<shotId>-*` whose `shotId` is not in `survivingShotIds` (regardless of `pinned`).

- [x] **Step 4: Run tests to verify pass**

Run: `swift test --filter ShotMediaStoreTests`
Expected: PASS (all tests green).

- [x] **Step 5: Commit**

```bash
git add Sources/HoyiData/StorageSandbox.swift Sources/HoyiData/ShotMedia Tests/HoyiDataTests/ShotMediaStoreTests.swift
git commit -m "feat(data): add sandbox-isolated ShotMediaStore with rolling cache and orphan reconciliation"
```

---

### Task 3: `HoyiNetwork` Open Protocol `Shot Camera v1`, Independent Secrets Store & Bonjour Discovery

**Files:**
- Modify: `Config/Info.plist:36-41` (append `_openhoyi-cam._tcp` to `NSBonjourServices`)
- Modify: `Sources/HoyiNetwork/Core/LanWireIdentity.swift:5-145` (add `.shotCamera`, ports `19735`/`19736`)
- Create: `Sources/HoyiNetwork/ShotCamera/ShotCameraProtocol.swift`
- Create: `Sources/HoyiNetwork/ShotCamera/ShotCameraPairingQRCodec.swift`
- Create: `Sources/HoyiNetwork/ShotCamera/ShotCameraSecretsStore.swift`
- Create: `Sources/HoyiNetwork/ShotCamera/ShotCameraPeerBrowser.swift`
- Test: `Tests/HoyiNetworkTests/ShotCameraProtocolTests.swift`

**Interfaces:**
- Consumes: `LanWireIdentity`, `SyncSigner`, `SyncProtocol` header constants (`X-Client-Id`, `X-Timestamp-Ms`, `X-Nonce`, `X-Signature`), `CredentialVault`, `StorageSandbox`, `BonjourServiceAdvertiser`
- Produces:
  - `LanServiceKind.shotCamera` (`serviceType = "_openhoyi-cam._tcp"`, `defaultPort(.live) = 19735`, `defaultPort(.mock) = 19736`)
  - `ShotCameraProtocol` constants, DTOs (`ShotCameraInfoResponse`, `ShotCameraStartRequest`, `ShotCameraStartResponse`, `ShotCameraStopRequest`, `ShotCameraStopResponse`, `ShotCameraClipStatusResponse`, `ShotCameraPairCompleteRequest`, `ShotCameraPairRequest`, `ShotCameraPairPollResponse`, `ShotCameraManualEndpointConfig`), and `ShotCameraLanAddressPolicy.isAllowedPrivateHost(_ host: String) -> Bool`
  - `ShotCameraPairingQRCodec.encode(...) -> String` / `decode(_ uri: String) -> ShotCameraPairingQRPayload?` (`openhoyi://cam-pair?v=1&...`)
  - `public actor ShotCameraSecretsStore` (separate Keychain namespace from `BeanSyncSecretsStore`; stores paired server peers, paired client peers, and manual open-camera bearer tokens)
  - `public actor ShotCameraPeerBrowser` (discovers `_openhoyi-cam._tcp`, parses `v`/`sid`/`app`/`bt`/`dn`/`kind`/`mode`, filters cross-mode `bt` mismatches)

- [x] **Step 1: Write failing tests in `Tests/HoyiNetworkTests/ShotCameraProtocolTests.swift`**

```swift
import Foundation
import HoyiData
import Testing
@testable import HoyiNetwork

@Suite("ShotCameraProtocol & Pairing")
struct ShotCameraProtocolTests {
    @Test("LanServiceKind.shotCamera ports, Bonjour type, and SyncSigner header alignment")
    func testProtocolConstantsAndHeaders() {
        #expect(LanServiceKind.shotCamera.serviceType == "_openhoyi-cam._tcp")
        #expect(LanServiceKind.shotCamera.defaultPort(for: .live) == 19735)
        #expect(LanServiceKind.shotCamera.defaultPort(for: .mock) == 19736)
        #expect(ShotCameraProtocol.headerClientId == SyncProtocol.headerClientId)
        #expect(ShotCameraProtocol.headerTimestampMs == SyncProtocol.headerTimestampMs)
        #expect(ShotCameraProtocol.headerNonce == SyncProtocol.headerNonce)
        #expect(ShotCameraProtocol.headerSignature == SyncProtocol.headerSignature)
        #expect(ShotCameraProtocol.headerCameraProtocol == "X-Camera-Protocol")
    }

    @Test("Private LAN IP allowlist blocks public IPs and allows RFC1918/link-local/loopback")
    func testPrivateLanAddressPolicy() {
        #expect(ShotCameraLanAddressPolicy.isAllowedPrivateHost("192.168.1.50") == true)
        #expect(ShotCameraLanAddressPolicy.isAllowedPrivateHost("10.0.0.12") == true)
        #expect(ShotCameraLanAddressPolicy.isAllowedPrivateHost("172.20.10.4") == true)
        #expect(ShotCameraLanAddressPolicy.isAllowedPrivateHost("169.254.12.34") == true)
        #expect(ShotCameraLanAddressPolicy.isAllowedPrivateHost("127.0.0.1") == true)
        #expect(ShotCameraLanAddressPolicy.isAllowedPrivateHost("8.8.8.8") == false)
        #expect(ShotCameraLanAddressPolicy.isAllowedPrivateHost("example.com") == false)
    }

    @Test("QR codec round-trips openhoyi://cam-pair URI and rejects invalid schemes")
    func testPairingQRCodecRoundTrip() {
        let payload = ShotCameraPairingQRPayload(
            version: 1, serverId: "cam-srv-1", host: "192.168.1.25", port: 19735, pin: "482910", deviceName: "My iPhone"
        )
        let uri = ShotCameraPairingQRCodec.encode(payload)
        #expect(uri.hasPrefix("openhoyi://cam-pair?"))
        #expect(ShotCameraPairingQRCodec.decode(uri) == payload)
        #expect(ShotCameraPairingQRCodec.decode("https://evil.example/cam-pair") == nil)
    }

    @Test("Bonjour TXT parser enforces bt release/mock cross-sandbox filtering")
    func testBonjourTxtCrossSandboxFiltering() {
        let txt: [String: String] = [
            "v": "1", "sid": "srv-mock", "app": LanWireIdentity.mockServerAppId,
            "bt": "mock", "dn": "Mock Cam", "kind": "iphone_companion", "mode": "clip",
        ]
        #expect(ShotCameraPeerBrowser.parseHost(serviceName: "OpenHOYI-Cam-Mock", txt: txt, expectedBuildType: "release", excludeServerId: nil) == nil)
        let parsed = ShotCameraPeerBrowser.parseHost(serviceName: "OpenHOYI-Cam-Mock", txt: txt, expectedBuildType: "mock", excludeServerId: nil)
        #expect(parsed?.serverId == "srv-mock")
        #expect(parsed?.mode == .clip)
    }
}
```

- [x] **Step 2: Run test to verify failure**

Run: `swift test --filter ShotCameraProtocolTests`
Expected: FAIL with missing `shotCamera` / `ShotCameraProtocol`.

- [x] **Step 3: Implement `Info.plist`, `LanWireIdentity.swift`, and the 4 `HoyiNetwork/ShotCamera/` files**

- Add `<string>_openhoyi-cam._tcp</string>` to `NSBonjourServices` in `Config/Info.plist`.
- Update `LanWireIdentity.swift` with `.shotCamera`, `liveShotCameraPort: UInt16 = 19735`, `mockShotCameraPort: UInt16 = 19736`, prefix `"OpenHOYI-Cam-"`.
- Implement `ShotCameraProtocol.swift` defining exact routes (`/v1/camera/info`, `/v1/camera/pair/complete`, `/v1/camera/pair/request`, `/v1/camera/pair/status`, `/v1/camera/snapshot`, `/v1/camera/start`, `/v1/camera/stop`, `/v1/camera/clip`), error codes (`COMPANION_INACTIVE`, `UNAUTHORIZED`, `CLOCK_SKEW`, `REPLAY_NONCE`, `NOT_FOUND`, `BUSY_RECORDING`, `RANGE_NOT_SATISFIABLE`), `maxDownloadChunkBytes = 1_500_000`, `defaultMaxDurationSeconds = 180`, `calibratedMaxRttMs = 250`, and `ShotCameraLanAddressPolicy`.
- Implement `ShotCameraSecretsStore.swift` using a dedicated Keychain key prefix (`shot_camera.v1.*`, completely separate from `BeanSyncSecretsStore`) so camera peers never gain BeanShelf sync access.
- Implement `ShotCameraPairingQRCodec.swift` and `ShotCameraPeerBrowser.swift` mirroring `LanSyncPeerBrowser` with strict `bt` filtering and `ShotCameraPeerBrowser.parseHost(...)` static helper for pure unit testing.

- [x] **Step 4: Run tests to verify pass**

Run: `swift test --filter ShotCameraProtocolTests`
Expected: PASS.

- [x] **Step 5: Commit**

```bash
git add Config/Info.plist Sources/HoyiNetwork/Core/LanWireIdentity.swift Sources/HoyiNetwork/ShotCamera Tests/HoyiNetworkTests/ShotCameraProtocolTests.swift
git commit -m "feat(network): add Shot Camera v1 protocol, secrets store, and Bonjour browser"
```

---

### Task 4: `HoyiNetwork` `ShotCameraServerHost`, `ShotCameraClient` & `LanEcosystemCoordinator` Integration

**Files:**
- Create: `Sources/HoyiNetwork/ShotCamera/ShotCameraServerHost.swift`
- Create: `Sources/HoyiNetwork/ShotCamera/ShotCameraClient.swift`
- Modify: `Sources/HoyiNetwork/Runtime/LanEcosystemCoordinator.swift:95-210` (host `_openhoyi-cam._tcp` lifecycle & snapshot fields)
- Test: `Tests/HoyiNetworkTests/ShotCameraServerAndClientTests.swift`

**Interfaces:**
- Consumes: `HoyiNWHTTPServer`, `SyncSigner`, `ShotCameraProtocol`, `ShotCameraSecretsStore`, `LanEcosystemCoordinator`
- Produces:
  - `public protocol ShotCameraServerDelegate: Sendable` (`captureSnapshot(options:)`, `startLocalClip(request:)`, `stopLocalClip(request:)`, `clipStatus(clipId:)`, `readClipRange(clipId:offset:length:)`, `deleteClip(clipId:)`, `currentCapabilities()`)
  - `public actor ShotCameraServerHost` with `setCompanionActive(_ active: Bool)`, `generatePin()`, `approvePendingPair(pairSessionId:)`, `rejectPendingPair(pairSessionId:)`, `handle(_ request: HTTPRequest) async -> HTTPResponse`
  - `public actor ShotCameraClient` with:
    - `fetchInfo(endpoint:) async throws -> ShotCameraInfoResponse`
    - `pairWithPin(endpoint:pin:clientDeviceName:) async throws -> ShotCameraPairedHost`
    - `fetchSnapshot(endpoint:options:) async throws -> Data`
    - `startRecording(endpoint:request:) async throws -> ShotCameraCalibratedStartResult` (computes RTT midpoint `clockOffsetMs`, `videoStartOffsetMs`, `calibrationState`, `rttMs`)
    - `stopAndDownloadClip(endpoint:clipId:shotId:tailMs:destinationURL:onProgress:) async throws -> ShotCameraDownloadedClip` (polls `finalizing` up to 10s, downloads in `1.5 MiB` `Range` chunks, verifies `X-HOYI-File-SHA256`, sends `DELETE`)
    - `pollSnapshotFrame(endpoint:options:) async throws -> (jpegData: Data, receivedAtMs: Int64)` (used by `snapshot_bridge`)
  - `ShotCameraTimeCalibration.computeOffset(t0:t1:t2:t3:recordingFirstFrameAtMs:shotStartedAtMs:maxCalibratedRttMs:) -> ShotCameraCalibrationResult`

- [x] **Step 1: Write failing loopback integration & unit tests in `Tests/HoyiNetworkTests/ShotCameraServerAndClientTests.swift`**

```swift
import CryptoKit
import Foundation
import HoyiData
import Testing
@testable import HoyiNetwork

@Suite("ShotCameraServerHost & ShotCameraClient")
struct ShotCameraServerAndClientTests {
    @Test("RTT midpoint calibration yields calibrated for <=250ms and uncalibrated for >250ms or nil firstFrame")
    func testRttCalibrationMath() {
        // Server clock is +5000ms ahead of controller; RTT = 40ms; first frame at server 15100ms (= controller 10100ms)
        let ok = ShotCameraTimeCalibration.computeOffset(
            t0: 10_000, t1: 15_020, t2: 15_020, t3: 10_040,
            recordingFirstFrameAtMs: 15_100, shotStartedAtMs: 10_000
        )
        #expect(ok.calibrationState == .calibrated)
        #expect(ok.rttMs == 40)
        #expect(ok.videoStartOffsetMs == 100)

        let slow = ShotCameraTimeCalibration.computeOffset(
            t0: 10_000, t1: 15_150, t2: 15_150, t3: 10_300,
            recordingFirstFrameAtMs: 15_200, shotStartedAtMs: 10_000
        )
        #expect(slow.calibrationState == .uncalibrated)

        let missingFrame = ShotCameraTimeCalibration.computeOffset(
            t0: 10_000, t1: 15_010, t2: 15_010, t3: 10_020,
            recordingFirstFrameAtMs: nil, shotStartedAtMs: 10_000
        )
        #expect(missingFrame.calibrationState == .uncalibrated)
    }

    @Test("Review Focus #2: COMPANION_INACTIVE blocks snapshot/start/stop with 409 while allowing info and pending clip Range download + delete")
    func testCompanionInactiveBlocksCaptureButAllowsPendingClipDownload() async throws {
        // Spin up loopback HoyiNWHTTPServer with ShotCameraServerHost + fake delegate holding a 3.2 MiB clip
        // Pair via 6-digit PIN -> verify start & snapshot return 200 while companionActive == true
        // Flip await host.setCompanionActive(false), then assert:
        #expect(snapshotResp.statusCode == 409 && snapshotResp.bodyUTF8().contains(ShotCameraProtocol.errCompanionInactive))
        #expect(startResp.statusCode == 409 && startResp.bodyUTF8().contains(ShotCameraProtocol.errCompanionInactive))
        #expect(stopResp.statusCode == 409 && stopResp.bodyUTF8().contains(ShotCameraProtocol.errCompanionInactive))
        #expect(infoResp.companionActive == false)
        // Assert chunked Range download (3 chunks of <=1.5 MiB) succeeds with matching SHA-256 and DELETE clears spool
        #expect(downloaded.sha256 == expectedSha256 && downloaded.sizeBytes == 3_200_000)
        #expect(await fakeDelegate.deletedClipIds.contains(clipId))
    }

    @Test("Open dev camera allows Bearer token and explicit no-auth on private LAN, while iPhone companion rejects unauthenticated")
    func testOpenCameraAuthVsCompanionAuth() async throws {
        // Unauthenticated call to iPhone companion server MUST fail with 401 UNAUTHORIZED
        #expect(unauthCompanionResp.statusCode == 401 && unauthCompanionResp.bodyUTF8().contains(ShotCameraProtocol.errUnauthorized))
        // Open camera client with token sends Authorization: Bearer <token>; empty token sends no Authorization header
        #expect(capturedBearerHeader == "Bearer dev-secret-123")
        #expect(capturedNoAuthHeader == nil)
    }
}
```

- [x] **Step 2: Run tests to verify failure**

Run: `swift test --filter ShotCameraServerAndClientTests`
Expected: FAIL with undefined `ShotCameraServerHost` / `ShotCameraClient`.

- [x] **Step 3: Implement `ShotCameraServerHost.swift`, `ShotCameraClient.swift`, and wire `LanEcosystemCoordinator.swift`**

- `ShotCameraServerHost`:
  - Uses `SyncSigner.verifyRequest` + ±300s skew check + 4096-entry nonce replay guard + dual `clientId`+`IP` 5-failure pairing lockout (mirroring `BeanShelfSyncServerHost`).
  - Checks `companionActive == true` BEFORE delegating `/v1/camera/snapshot`, `/v1/camera/start`, `/v1/camera/stop`; otherwise returns HTTP `409` JSON `{"error":"COMPANION_INACTIVE"}`.
  - Serves `GET /v1/camera/clip/{clipId}` with HTTP `Range: bytes=start-end` (`206 Partial Content`, `Content-Range`, `X-HOYI-File-SHA256`, bounded slice `<= 2 MiB`) and `DELETE /v1/camera/clip/{clipId}` even when `companionActive == false` (so interrupted transfers finish automatically while app is foregrounded).
  - Enforces max recording failsafe (`maxDurationSeconds`, default `180s`) and pending clip spool eviction (`<= 5` clips, `24h` TTL).
- `ShotCameraClient`:
  - Uses ephemeral `URLSession` (`timeoutIntervalForRequest = 15`, zero redirects) and validates `ShotCameraLanAddressPolicy.isAllowedPrivateHost` before every network call.
  - Signs companion requests via `SyncSigner.signRequest` with `X-Client-Id`/`X-Timestamp-Ms`/`X-Nonce`/`X-Signature` + `X-Camera-Protocol: 1`; for `open_camera`, attaches `Authorization: Bearer <token>` if non-empty.
  - Implements `ShotCameraTimeCalibration.computeOffset` (`rttMs <= 250 && recordingFirstFrameAtMs != nil` -> `.calibrated`, else `.uncalibrated`).
  - Downloads clips in `1.5 MiB` `Range` chunks to a temp file, verifies SHA-256 against `X-HOYI-File-SHA256`, atomically moves to `destinationURL`, then sends best-effort `DELETE /v1/camera/clip/{clipId}`.
  - For `snapshot_bridge`, best-effort `POST /v1/camera/start` & `/stop` treat `404`/`501` as non-fatal no-ops.
- `LanEcosystemCoordinator`: add optional `shotCameraHost` lifecycle (start/stop on foreground/background/backup-restore alongside BeanShelf & Open MCP) and expose `shotCameraEnabled`, `shotCameraState`, `shotCameraBoundPort`, `shotCameraPin`, `shotCameraQrURI`, `pendingShotCameraPairs`, `pairedShotCameraPeers`, `shotCameraCompanionActive` in `LanEcosystemSnapshot`.

- [x] **Step 4: Run tests to verify pass**

Run: `swift test --filter ShotCameraServerAndClientTests`
Expected: PASS.

- [x] **Step 5: Commit**

```bash
git add Sources/HoyiNetwork/ShotCamera Sources/HoyiNetwork/Runtime/LanEcosystemCoordinator.swift Tests/HoyiNetworkTests/ShotCameraServerAndClientTests.swift
git commit -m "feat(network): implement ShotCameraServerHost, ShotCameraClient, and LAN coordinator wiring"
```

---

### Task 5: `HoyiAI` Telemetry-Aligned Keyframe Planner & 3×3 Contact Sheet Renderer

**Files:**
- Create: `Sources/HoyiAI/ShotVideo/ShotVideoKeyframePlanner.swift`
- Create: `Sources/HoyiAI/ShotVideo/ShotVideoContactSheetRenderer.swift`
- Test: `Tests/HoyiAITests/ShotVideoKeyframeTests.swift`

**Interfaces:**
- Consumes: `ShotPoint`, `ShotStageMarker`, `ShotPhysicsDiagnostics`, `ShotMediaCalibrationState`, `AiAttachmentImages.processImage(_:)`
- Produces:
  - `ShotKeyframeMilestone` (`.preWet`, `.firstDrip`, `.confluence`, `.channelSpike`, `.stageTransition`, `.midExtraction`, `.blonding`, `.stopTail`, `.uncalibratedUniform`)
  - `ShotPlannedKeyframe` (`index: Int`, `videoTimeMs: Int64`, `shotElapsedMs: Int64?`, `milestone: ShotKeyframeMilestone`, `pressureBar: Double?`, `flowMlPerSec: Double?`, `beverageWeightGrams: Double?`, `isAnomalyHighlight: Bool`, `watermarkLabel: String`)
  - `ShotKeyframePlan` (`timelineCalibrated: Bool`, `gridColumns: Int`, `gridRows: Int`, `sheetFrames: [ShotPlannedKeyframe]`, `detailFrames: [ShotPlannedKeyframe]`)
  - `ShotVideoKeyframePlanner.plan(shotDurationMs:clipDurationMs:effectiveVideoStartOffsetMs:calibrationState:points:diagnostics:stageMarkers:) -> ShotKeyframePlan`
  - `ShotVideoContactSheetRenderer.render(videoURL:plan:) async throws -> ShotRenderedVisualPackage` (`contactSheet: AiProcessedImage`, `detailImages: [AiProcessedImage]`, `metadataJSON: String`)

- [x] **Step 1: Write failing tests in `Tests/HoyiAITests/ShotVideoKeyframeTests.swift`**

```swift
import AVFoundation
import CoreGraphics
import Foundation
import HoyiData
import Testing
@testable import HoyiAI

@Suite("ShotVideoKeyframePlanner & ContactSheetRenderer")
struct ShotVideoKeyframeTests {
    @Test("Calibrated 32s shot selects <=9 ordered frames prioritizing firstDrip and peakChannelSpike plus 1 detail frame")
    func testCalibratedNormalShotPlan() {
        let points = (0...320).map { i in
            ShotPoint(elapsedMs: Int64(i * 100), pressureTenthsBar: 90, machineFlowTenthsMlPerSecond: 18,
                      waterTenthsMl: i * 2, temperatureHundredthsC: 9300, weightHundredthsGram: i * 12,
                      beverageHundredthsGram: max(0, (i - 60) * 15))
        }
        let diag = ShotPhysicsDiagnostics.fixture(firstDripSeconds: 6.0, transientChannelSpikeCount: 2, peakChannelSpikeSeconds: 16.4)
        let plan = ShotVideoKeyframePlanner.plan(
            shotDurationMs: 32_000, clipDurationMs: 34_000, effectiveVideoStartOffsetMs: 0,
            calibrationState: .calibrated, points: points, diagnostics: diag, stageMarkers: []
        )
        #expect(plan.timelineCalibrated == true)
        #expect(plan.sheetFrames.count == 9)
        #expect(plan.gridColumns == 3 && plan.gridRows == 3)
        #expect(plan.sheetFrames.contains(where: { $0.milestone == .firstDrip }))
        #expect(plan.sheetFrames.contains(where: { $0.milestone == .channelSpike && $0.isAnomalyHighlight }))
        #expect(plan.detailFrames.count == 1)
        #expect(plan.detailFrames[0].milestone == .channelSpike)
    }

    @Test("Review Focus #3: Calibrated planner skips out-of-range anchors and NEVER clamps to 0 or clipEnd")
    func testCalibratedPlannerSkipsOutOfRangeAnchorsNeverClamps() {
        let points = (0...300).map { i in
            ShotPoint(elapsedMs: Int64(i * 100), pressureTenthsBar: 85, machineFlowTenthsMlPerSecond: 20,
                      waterTenthsMl: i * 2, temperatureHundredthsC: 9300, weightHundredthsGram: nil)
        }
        // Video started 10s late (offset = +10_000ms) and lasts only 12s (covers shot 10s..22s)
        // firstDrip at 5.0s is BEFORE video start; peakChannelSpike at 25.0s is AFTER video end!
        let diag = ShotPhysicsDiagnostics.fixture(firstDripSeconds: 5.0, transientChannelSpikeCount: 1, peakChannelSpikeSeconds: 25.0)
        let plan = ShotVideoKeyframePlanner.plan(
            shotDurationMs: 30_000, clipDurationMs: 12_000, effectiveVideoStartOffsetMs: 10_000,
            calibrationState: .calibrated, points: points, diagnostics: diag, stageMarkers: []
        )
        #expect(plan.sheetFrames.allSatisfy { $0.videoTimeMs >= 0 && $0.videoTimeMs <= 12_000 })
        #expect(!plan.sheetFrames.contains(where: { $0.milestone == .firstDrip }))
        #expect(!plan.sheetFrames.contains(where: { $0.milestone == .channelSpike }))
        #expect(plan.detailFrames.isEmpty)
        #expect(plan.sheetFrames.count >= 4)
    }

    @Test("Uncalibrated clip produces uniform V+XX.Xs labels with zero telemetry badges and zero detail frames")
    func testUncalibratedFallbackPlan() {
        let diag = ShotPhysicsDiagnostics.fixture(firstDripSeconds: 6.0, transientChannelSpikeCount: 3, peakChannelSpikeSeconds: 14.0)
        let plan = ShotVideoKeyframePlanner.plan(
            shotDurationMs: 30_000, clipDurationMs: 28_000, effectiveVideoStartOffsetMs: 0,
            calibrationState: .uncalibrated, points: [], diagnostics: diag, stageMarkers: []
        )
        #expect(plan.timelineCalibrated == false)
        #expect(plan.detailFrames.isEmpty)
        #expect(plan.sheetFrames.allSatisfy { $0.shotElapsedMs == nil && $0.watermarkLabel.contains("V+") && !$0.isAnomalyHighlight })
    }

    @Test("ContactSheetRenderer builds EXIF-free <=1 MiB JPEG from synthetic MP4")
    func testContactSheetRendererProducesCleanJpeg() async throws {
        // Generate a 2-second 320x240 synthetic H.264 MP4 via AVAssetWriter in temp dir,
        // plan 4 frames (2x2), render, and verify AiAttachmentImages.hasStrippedMetadata == true and <= 1 MiB.
    }
}
```

- [x] **Step 2: Run tests to verify failure**

Run: `swift test --filter ShotVideoKeyframeTests`
Expected: FAIL with missing `ShotVideoKeyframePlanner`.

- [x] **Step 3: Implement `ShotVideoKeyframePlanner.swift` and `ShotVideoContactSheetRenderer.swift`**

- `ShotVideoKeyframePlanner`:
  - Calibrated path: computes overlap `[overlapStart, overlapEnd] = [max(0, effectiveOffset), min(shotDurationMs, effectiveOffset + clipDurationMs)]`. Rejects every anchor outside `[overlapStart, overlapEnd]` (ZERO clamping!). Prioritizes `channelSpike > firstDrip > confluence > stageTransition > preWet/blonding/stopTail`, deduplicating anchors closer than `1200 ms`, backfilling evenly inside `[overlapStart, overlapEnd]` up to `9` frames (for overlap `< 9000 ms`, caps at `4` (`2×2`) or `6` (`3×2`) frames). Adds at most 1–2 detail frames (`channelSpike` first when in-range). Formats labels `#N XX.Xs | P.Pbar | Q.QmL/s | W.Wg` (+ `[!]` on `isAnomalyHighlight`).
  - Uncalibrated path: samples uniformly across `[0.05 * clipDurationMs, 0.95 * clipDurationMs]` (`4`/`6`/`9` frames by clip length), `shotElapsedMs = nil`, `detailFrames = []`, label `#N V+XX.Xs`.
- `ShotVideoContactSheetRenderer`:
  - Decodes frames with `AVAssetImageGenerator` (`appliesPreferredTrackTransform = true`, `requestedTimeToleranceBefore/After = CMTime(value: 150, timescale: 1000)`).
  - Draws opaque sRGB `CGContext` grid (`720×720` per cell -> `2160×2160` for `3×3`, center-cropped square per cell) with high-contrast dark semi-transparent header bar + CoreText white/amber watermark text.
  - Passes sheet + each detail image through `AiAttachmentImages.processImage` and serializes `metadataJSON` (`dataOnly: true`, `timelineCalibrated`, `frames: [...]`).

- [x] **Step 4: Run tests to verify pass**

Run: `swift test --filter ShotVideoKeyframeTests`
Expected: PASS.

- [x] **Step 5: Commit**

```bash
git add Sources/HoyiAI/ShotVideo Tests/HoyiAITests/ShotVideoKeyframeTests.swift
git commit -m "feat(ai): add telemetry-aligned ShotVideoKeyframePlanner and contact sheet renderer"
```

---

### Task 6: `HoyiAI` Vision Gate Fix, Keychain Grant v2 (`ShotReviewPreferences`), Auto-Review Visual Opt-In & Prompt Guidelines

**Files:**
- Modify: `Sources/HoyiAI/Core/AiModelPolicy.swift:59-83` (add `supportsVision(for:modelId:)`)
- Modify: `Sources/HoyiAI/Transport/AiCanonicalWire.swift:361-368` (use `request.modelId` in `ensureVisionAllowed`)
- Modify: `Sources/HoyiAI/ShotReview/ShotReviewPreferences.swift:1-352` (Keychain Grant v2 with `visualAuthorized` + `normalizedBaseURL` binding + auto-reset)
- Modify: `Sources/HoyiAI/ShotReview/ShotReviewWire.swift:50-100` (optional visual contact sheet prompt addendum)
- Modify: `Sources/HoyiAI/ShotReview/AutomaticShotReviewController.swift:100-235` (accept optional `visualImage: AiInlineImagePayload?` & check `isVisualAuthorized`)
- Modify: `Sources/HoyiAI/Agent/AiPromptTemplates.swift:80-196` (bottomless visual review guidelines & uncalibrated honesty rule)
- Test: `Tests/HoyiAITests/ShotReviewVisualAuthorizationTests.swift`

**Interfaces:**
- Consumes: `ShotReviewPreferences`, `AiKeyStore`, `AiProviderProfile`, `ShotRenderedVisualPackage`
- Produces:
  - `AiModelPolicy.supportsVision(for profile: AiProviderProfile, modelId: String) -> Bool`
  - `ShotReviewAuthorizationSnapshot.isVisualAuthorized: Bool`
  - `ShotReviewPreferences.enableVisual(forProfile profile: AiProviderProfile) async throws -> ShotReviewAuthorizationSnapshot`
  - `ShotReviewPreferences.disableVisual() async throws -> ShotReviewAuthorizationSnapshot`
  - `ShotReviewPreferences.isVisualAuthorized(forProfile profile: AiProviderProfile) async -> Bool`
  - `AutomaticShotReviewController.reviewShotIfEligible(..., visualContactSheet: AiInlineImagePayload? = nil, visualTimelineCalibrated: Bool = true)`

- [x] **Step 1: Write failing tests in `Tests/HoyiAITests/ShotReviewVisualAuthorizationTests.swift`**

```swift
import Foundation
import HoyiData
import Testing
@testable import HoyiAI

@Suite("ShotReview Visual Grant v2 & ModelId Vision Gate")
struct ShotReviewVisualAuthorizationTests {
    @Test("DeepSeek v4-pro chat profile allows deepseek-flash auto-review vision via modelId check")
    func testDeepSeekV4ProAllowsFlashVisionRequest() throws {
        var profile = AiProviderPresetCatalog.defaultDeepSeekProfile()
        profile.modelId = AiDeepSeekModel.v4Pro.rawValue
        profile.capabilities.supportsVision = false
        #expect(AiModelPolicy.supportsVision(for: profile, modelId: AiDeepSeekModel.v4Pro.rawValue) == false)
        #expect(AiModelPolicy.supportsVision(for: profile, modelId: AiDeepSeekModel.flash.rawValue) == true)
        let req = AiCanonicalTurnRequest(
            profile: profile, modelId: AiDeepSeekModel.flash.rawValue, systemPrompt: "s",
            messages: [AiCanonicalMessage(role: .user, text: "hi", images: [AiInlineImagePayload(mimeType: "image/jpeg", base64Data: "AA==")])],
            tools: [], thinkingEnabled: false, reasoningEffort: .low
        )
        #expect(throws: Never.self) { try AiWireJSON.ensureVisionAllowed(for: req) }
    }

    @Test("Review Focus #4: Visual auto-review grant auto-resets on baseURL change, profile switch, or API key epoch rotation")
    func testVisualAutoReviewAutoResetsOnBaseUrlOrProfileChange() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let sandbox = StorageSandbox(mode: .mock, baseDirectory: base)
        try sandbox.prepareDirectories()
        let vault = InMemoryCredentialVault()
        let keyStore = AiKeyStore(sandbox: sandbox, vault: vault)
        let prefs = ShotReviewPreferences(sandbox: sandbox, vault: vault, keyStore: keyStore)
        var localProfile = AiProviderProfile(
            id: "ollama_local", name: "Local Ollama", protocolKind: .openAICompatible,
            baseURL: "http://127.0.0.1:11434/v1", modelId: "llava", allowsEmptyApiKey: true,
            capabilities: AiProviderCapabilities(supportsVision: true, supportsReasoningEffort: false, supportsWebSearch: false, contextWindowTokens: 32_000)
        )
        _ = try await prefs.enable(forProfileId: localProfile.id)
        _ = try await prefs.enableVisual(forProfile: localProfile)
        #expect(await prefs.isVisualAuthorized(forProfile: localProfile) == true)

        // Switching baseURL to a cloud endpoint MUST invalidate visual authorization immediately
        localProfile.baseURL = "https://api.openai.com/v1"
        #expect(await prefs.isVisualAuthorized(forProfile: localProfile) == false)

        // Re-enabling on cloud profile, then rotating API key epoch MUST invalidate visual authorization
        _ = try await prefs.enableVisual(forProfile: localProfile)
        #expect(await prefs.isVisualAuthorized(forProfile: localProfile) == true)
        try keyStore.saveApiKey("sk-new-rotated-key-1234", forProfileId: localProfile.id)
        #expect(await prefs.isVisualAuthorized(forProfile: localProfile) == false)
    }

    @Test("Legacy v1 Keychain grant loads with telemetry authorized and visualAuthorized == false")
    func testLegacyV1GrantDefaultsVisualOff() async throws {
        // Write v1 grant JSON directly into InMemoryCredentialVault + prefs and verify
        // snapshot.isAuthorized == true while snapshot.isVisualAuthorized == false.
    }
}
```

- [x] **Step 2: Run tests to verify failure**

Run: `swift test --filter ShotReviewVisualAuthorizationTests`
Expected: FAIL with missing `supportsVision(for:modelId:)` and `enableVisual`.

- [x] **Step 3: Implement vision gate fix, Keychain Grant v2, and prompt/controller integration**

- `AiModelPolicy.supportsVision(for:modelId:)`: for `.deepseekOfficial`, returns `supportsVision(deepSeekModelId: modelId)`; for other protocols, returns `profile.capabilities.supportsVision`. Update `AiWireJSON.ensureVisionAllowed` to check `AiModelPolicy.supportsVision(for: request.profile, modelId: request.modelId)`.
- `ShotReviewPreferences`: extend `KeychainGrantPayload` to decode both `version == 1` (`visualAuthorized = false`, `normalizedBaseURL = nil`) and `version == 2` (`visualAuthorized: Bool`, `normalizedBaseURL: String?`). `enableVisual(forProfile:)` requires active telemetry grant, `!revocationUnconfirmed`, writes v2 Keychain payload + preference fields (`visual_enabled`, `bound_base_url`), and bumps `consentRevision`. `snapshot(forProfile:)` requires `grant.version == 2`, `grant.visualAuthorized == true`, `grant.normalizedBaseURL == normalizedBaseURL(profile.baseURL)`, matching `profileId`, and matching `epoch`. `disableVisual()` clears visual fields while preserving telemetry grant.
- `AutomaticShotReviewController`: when `visualContactSheet != nil`, checks BOTH `await preferences.isVisualAuthorized(forProfile: targetProfile)` AND `AiModelPolicy.supportsVision(for: targetProfile, modelId: effectiveModelId)`; if either is false, silently omits the image and runs telemetry-only (never failing the review).
- `AiPromptTemplates`: add concise bottomless-portafilter visual diagnosis rules (correlating `#1..#9` wetting, donut ring, spurting/channeling, confluence, blonding with `extraction_samples` / `physicsDiagnostics`; refusing to fabricate visual issues when lighting/angle is unclear; obeying `timelineCalibrated: false` when uncalibrated).

- [x] **Step 4: Run tests to verify pass**

Run: `swift test --filter ShotReviewVisualAuthorizationTests`
Expected: PASS; also run `swift test --filter HoyiAITests` to ensure zero regressions in existing `m5b`/`m5f`/`m6d` tests.

- [x] **Step 5: Commit**

```bash
git add Sources/HoyiAI Tests/HoyiAITests/ShotReviewVisualAuthorizationTests.swift
git commit -m "feat(ai): add Keychain Grant v2 visual auto-review gate and modelId vision check"
```

---

### Task 7: `HoyiApp` Unified `ShotCameraSource` Implementations & `ShotCaptureCoordinator` Lifecycle Bridge

**Files:**
- Create: `Sources/HoyiData/ShotMedia/ShotCaptureSessionTracker.swift`
- Create: `Sources/HoyiApp/Camera/ShotCameraSource.swift`
- Create: `Sources/HoyiApp/Camera/LocalAVShotCameraSource.swift`
- Create: `Sources/HoyiApp/Camera/RemoteHttpShotCameraSource.swift`
- Create: `Sources/HoyiApp/Camera/MockShotCameraSource.swift`
- Create: `Sources/HoyiApp/Camera/ShotCaptureCoordinator.swift`
- Create: `Sources/HoyiApp/Shell/AppShellStore+ShotCamera.swift`
- Modify: `Sources/HoyiApp/Shell/AppShellStore.swift` (wire extraction lifecycle callbacks, `refreshHistory()` orphan reconciliation, `deleteHistoryEntry` media cleanup, `backupRestore` cancellation barrier, and Companion BLE auto-reconnect pause)
- Test: `Tests/HoyiDataTests/ShotCaptureSessionTrackerTests.swift`

**Interfaces:**
- Consumes: `ShotMediaStore`, `ShotCameraClient`, `ShotCameraServerHost`, `ShotCameraSecretsStore`, `ShotCameraPeerBrowser`, `LanEcosystemCoordinator`
- Produces:
  - `ShotCaptureSessionTracker` (pure `Sendable` state machine in `HoyiData` tested via `swift test`)
  - `ShotCameraMode` (`.off`, `.local`, `.remoteCompanion`)
  - `ShotCameraSource` protocol + `LocalAVShotCameraSource` (includes `.external` UVC on iPadOS 17+, silent `AVAssetWriter` HEVC/H.264 720p/1080p, focus/AE lock, torch) + `RemoteHttpShotCameraSource` (`clip` + `snapshot_bridge` local `AVAssetWriter` muxing) + `MockShotCameraSource`
  - `@MainActor @Observable final class ShotCaptureCoordinator`
  - `AppShellStore.enterShotCameraCompanionMode() async -> Bool` / `exitShotCameraCompanionMode() async` (blocks entry if brewing; pauses `AutomaticConnectionGate` & disconnects idle BLE coffee/scale; restores on exit)

- [x] **Step 1: Write failing state-machine tests covering back-to-back shot tail truncation (Review Focus #1)**

Place pure transition logic (`ShotCaptureSessionTracker`) in `Sources/HoyiData/ShotMedia/ShotCaptureSessionTracker.swift` and test in `Tests/HoyiDataTests/ShotCaptureSessionTrackerTests.swift`:
```swift
@Test("Review Focus #1: Back-to-back shot started during post-stop drip tail truncates previous clip and starts new shot cleanly")
func testBackToBackShotDuringPostStopTailTruncatesPreviousAndStartsNext() {
    var tracker = ShotCaptureSessionTracker(defaultTailMs: 2_500, maxTailMs: 8_000)
    #expect(tracker.onShotStarted(shotId: "shot_1", startedAtMs: 1_000) == .startCapture(shotId: "shot_1", startedAtMs: 1_000))
    #expect(tracker.onShotEnded(shotId: "shot_1", endedAtMs: 31_000, waitForDrip: true) == .enterTail(shotId: "shot_1", deadlineMs: 39_000))
    // User starts shot_2 just 1.2s later while shot_1 is still in tail!
    let actions = tracker.onShotStartedDuringTail(shotId: "shot_2", startedAtMs: 32_200)
    #expect(actions == [.stopCaptureImmediately(shotId: "shot_1"), .startCapture(shotId: "shot_2", startedAtMs: 32_200)])
    #expect(tracker.activeShotId == "shot_2")
}
```

- [x] **Step 2: Run test to verify failure**

Run: `swift test --filter ShotCaptureSessionTrackerTests`
Expected: FAIL with missing `ShotCaptureSessionTracker`.

- [x] **Step 3: Implement `ShotCaptureSessionTracker`, all 3 `ShotCameraSource` classes, `ShotCaptureCoordinator`, and `AppShellStore` hooks**

- Keep `ShotCaptureCoordinator` strictly zero-BLE-handle: `AppShellStore` pushes read-only lifecycle notifications (`onExtractionStarted`, `onExtractionEnded`, `onPostStopDripSettled`, `cancelAllForBackupRestore`).
- In `LocalAVShotCameraSource`: request `.video` only (never `.audio`), discover `[.builtInWideAngleCamera, .builtInUltraWideCamera, .builtInTelephotoCamera, .external]` (on iPadOS 17+), configure `AVAssetWriter` with `AVVideoCodecType.hevc` fallback `.h264`, silent video track only, and clean `applyPreferredTrackTransform`.
- In `RemoteHttpShotCameraSource`: support `clip` (start -> stop -> chunked download -> SHA-256 verify -> `ShotMediaStore.saveClip`) and `snapshot_bridge` (2–5 fps `pollSnapshotFrame` -> local `AVAssetWriter` mux -> calibrated `ShotMediaRecord`), plus `retryPendingDownload(forShotId:)` for interrupted transfers.
- In `AppShellStore.swift`:
  - Call `await shotMediaStore?.reconcile(survivingShotIds: Set(loadedEntries.map(\.id)))` inside `refreshHistory()`.
  - Call `try? await shotMediaStore?.deleteMedia(forShotId: id)` inside `deleteHistoryEntry(id:)`.
  - Call `await shotCaptureCoordinator?.cancelAllForBackupRestore()` inside the backup restore / sandbox switch barrier.
  - Implement `enterShotCameraCompanionMode()`: guard `!isShotActiveOrUnsettled && !isStartingExtraction`, set `isShotCameraCompanionActive = true`, pause BLE auto-reconnect for both coffee and scale (disconnecting idle peripherals), and call `lanEcosystem.setShotCameraCompanionActive(true)`. Reverse cleanly in `exitShotCameraCompanionMode()`.

- [x] **Step 4: Sync Xcode project and verify build & tests**

Run: `xcodegen generate && swift test --filter ShotCaptureSessionTrackerTests`
Expected: Xcode project regenerated cleanly; SwiftPM tests PASS.

- [x] **Step 5: Commit**

```bash
git add Sources/HoyiData/ShotMedia/ShotCaptureSessionTracker.swift Tests/HoyiDataTests/ShotCaptureSessionTrackerTests.swift Sources/HoyiApp/Camera Sources/HoyiApp/Shell/AppShellStore+ShotCamera.swift Sources/HoyiApp/Shell/AppShellStore.swift
git commit -m "feat(app): add ShotCameraSource drivers, ShotCaptureCoordinator, and BLE-safe lifecycle hooks"
```

---

### Task 8: `HoyiApp` DeviceHub `.camera` Section, iPhone Full-Screen Companion Screen & Extraction Framing Pill

**Files:**
- Modify: `Sources/HoyiApp/Devices/DeviceHubWorkbenchView.swift:9-50` (add `.camera` to `DeviceHubSection.deviceItems`)
- Create: `Sources/HoyiApp/Camera/ShotCameraSettingsView.swift`
- Create: `Sources/HoyiApp/Camera/ShotCameraCompanionView.swift`
- Create: `Sources/HoyiApp/Camera/ExtractionCameraPillView.swift`
- Modify: `Sources/HoyiApp/Extraction/ExtractionView.swift` (mount compact camera status pill & framing popover without crowding left-40% header or obscuring emergency stop)
- Modify: `Sources/HoyiApp/Localization/` (add natural zh-Hans & en strings for camera settings, companion mode, privacy confirmations, and 30-day pin notice)

**Interfaces:**
- Consumes: `ShotCaptureCoordinator`, `AppShellStore+ShotCamera`, `LanQrCodeView`, `DeviceHubWorkbenchView`
- Produces:
  - DeviceHub `.camera` detail pane (`accessibilityIdentifier: "device_hub_item_camera"`) with mode selector (`关闭` / `本机摄像头（含 USB-C 外接）` / `无线镜头伴侣（iPhone / 开源摄像头）`), Bonjour peer list, 6-digit PIN/QR pairing sheet, manual LAN dev-camera form (IP + port + optional Bearer token + inline trusted-LAN warning when token empty), test snapshot preview + torch toggle, resolution/quota controls, storage usage + clear-unpinned button, and "将本机作为无线镜头" button.
  - Full-screen `ShotCameraCompanionView` (`accessibilityIdentifier: "shot_camera_companion_root"`) with live `AVCaptureVideoPreviewLayer`, centered circular portafilter reticle, lens selector (`0.5×`/`1×`/`2×`/`3×`), tap-to-focus/AE-AF lock, torch brightness toggle, pairing QR/PIN button, BLE-paused badge, `REC` timer pill, idle dimming + `isIdleTimerDisabled = true` (restored on disappear).
  - Compact `ExtractionCameraPillView` (`accessibilityIdentifier: "extraction_camera_pill"`) opening pre-brew framing popover (live preview for local, snapshot refresh + torch toggle for remote).

- [x] **Step 1: Add `.camera` to `DeviceHubSection` and build `ShotCameraSettingsView`, `ShotCameraCompanionView`, and `ExtractionCameraPillView`**

Ensure every interactive button uses `.hoyiTouchTarget(minWidth: 48, minHeight: 48)`, every section boundary uses `.hoyiTypeBoundary()`, and non-lazy `VStack`/`HStack` is used for small control groups under 440pt Dynamic Island landscape.

- [x] **Step 2: Mount `ExtractionCameraPillView` cleanly in `ExtractionView`**

Show the pill ONLY when `shotCaptureCoordinator.mode != .off`, respecting landscape left-40% header capsule limits and keeping emergency stop completely unobstructed.

- [x] **Step 3: Regenerate Xcode project and build for iOS Simulator**

Run: `xcodegen generate && xcodebuild -project OpenHOYI.xcodeproj -scheme OpenHOYI-Mock -destination 'generic/platform=iOS Simulator' build`
Expected: BUILD SUCCEEDED with zero Swift 6 concurrency warnings/errors.

- [x] **Step 4: Commit**

```bash
git add Sources/HoyiApp/Devices/DeviceHubWorkbenchView.swift Sources/HoyiApp/Camera Sources/HoyiApp/Extraction/ExtractionView.swift Sources/HoyiApp/Localization
git commit -m "feat(ui): add DeviceHub camera hub, iPhone companion screen, and extraction framing popover"
```

---

### Task 9: `HoyiApp` History Bidirectional Curve↔Video Playback & HOYI.AI Visual Review Integration

**Files:**
- Modify: `Sources/HoyiApp/Extraction/LiveExtractionCanvasChart.swift:20-95` (add optional `externalCursorElapsedMs: Int64?` and `onScrubElapsedMsChanged: ((Int64?) -> Void)?`)
- Create: `Sources/HoyiApp/History/ShotVideoPlaybackPanelView.swift`
- Modify: `Sources/HoyiApp/History/HistoryListAndDetailView.swift:565-735` (mount `ShotVideoPlaybackPanelView` synced bidirectionally with `LiveExtractionCanvasChart`, add pending-clip retry banner, wire "AI 结合画面深度复盘")
- Modify: `Sources/HoyiApp/AI/AppAiCoordinator.swift` (auto-stage 3×3 contact sheet + optional peak-spike close-up on `openAiDeepAnalysis(forShotId:)`, show non-blocking hint on text-only profile, wait `<= 10s` bounded window for opt-in visual auto-review with silent telemetry fallback)
- Modify: `Sources/HoyiApp/AI/AiSettingsSectionCard.swift` (add "AI 深度复盘自动附带无底画面" toggle default ON, and "自动三行快评附带无底画面" toggle default OFF backed by Keychain Grant v2 privacy confirmation dialog + reset notice)
- Modify: `Sources/HoyiApp/Shell/AppShellStore+M5bAI.swift`

**Interfaces:**
- Consumes: `ShotMediaStore`, `ShotVideoKeyframePlanner`, `ShotVideoContactSheetRenderer`, `ShotReviewPreferences` Grant v2, `HorizontalChartScrubOverlay` (via `LiveExtractionCanvasChart`)
- Produces:
  - `ShotVideoPlaybackPanelView` (`accessibilityIdentifier: "history_shot_video_panel"`) with collapsible `AVPlayer` surface, `0.5×`/`1×` playback toggle, ~30 Hz periodic time observer driving `externalCursorElapsedMs`, throttled seek (`toleranceBefore/After = 100ms`) driven by `onScrubElapsedMsChanged`, `±0.5s` manual offset nudge + confirm button, pin button (showing explicit 30-day history note & handling `.pinBudgetExceeded`), Photos export button, delete-video-only button, and uncalibrated badge.
  - `AppAiCoordinator.prepareShotVisualAttachments(forShotId:)` returning staged `[AiPreparedAttachment]` + structured `videoKeyframeIndex` prompt context.

- [x] **Step 1: Extend `LiveExtractionCanvasChart` with external cursor and scrub callback**

Wire `externalCursorElapsedMs` so video playback smoothly moves the vertical indicator line without hijacking user touch scrubbing; whenever user scrubs via `HorizontalChartScrubOverlay`, invoke `onScrubElapsedMsChanged(elapsedMs)` so `ShotVideoPlaybackPanelView` pauses playback (if playing) and seeks smoothly.

- [x] **Step 2: Build `ShotVideoPlaybackPanelView` and integrate into `HistoryListAndDetailView`**

Keep shallow SwiftUI type depth (`.hoyiTypeBoundary()`), honor portrait vs landscape two-pane layout, support `transferState == .pendingDownload` one-tap retry button, and wire "AI 结合画面深度复盘" to `store.openAiDeepAnalysis(forShotId: entry.id)`.

- [x] **Step 3: Wire HOYI.AI auto-staging, Keychain Grant v2 UI confirmation, and bounded opt-in visual auto-review**

- In `AppAiCoordinator`: on `openAiDeepAnalysis(forShotId:)`, check `autoAttachShotVideoInDeepReview` (default `true`), check ready `ShotMediaRecord`, verify `AiModelPolicy.supportsVision(for: activeProfile, modelId: activeProfile.modelId)` (if false, surface non-blocking banner and continue telemetry-only), lazily build/load cached 3×3 sheet (+ 1 peak-spike close-up when calibrated & present), stage in composer draft so user can inspect or remove before sending, and include the `dataOnly: true` frame index JSON in the turn context.
- For automatic 3-line review: if `await shotReviewPreferences.isVisualAuthorized(forProfile: reviewProfile)` and `AiModelPolicy.supportsVision(for: reviewProfile, modelId: effectiveModelId)`, await shot video readiness up to `10s`, render/load 1 contact sheet JPEG, and pass `visualContactSheet` to `AutomaticShotReviewController`; on timeout/missing/error, fall back silently to telemetry-only.

- [x] **Step 4: Regenerate Xcode project and build for iOS Simulator**

Run: `xcodegen generate && xcodebuild -project OpenHOYI.xcodeproj -scheme OpenHOYI-Mock -destination 'generic/platform=iOS Simulator' build`
Expected: BUILD SUCCEEDED.

- [x] **Step 5: Commit**

```bash
git add Sources/HoyiApp/Extraction/LiveExtractionCanvasChart.swift Sources/HoyiApp/History Sources/HoyiApp/AI Sources/HoyiApp/Shell/AppShellStore+M5bAI.swift
git commit -m "feat(ui,ai): wire curve-synced shot video playback and HOYI.AI visual review"
```

---

### Task 10: Dual-Simulator Mock UI Tests, Documentation Sync & Full Verification Gates

**Files:**
- Create: `UITests/HoyiAppUITests/M8ShotVideoCaptureUITests.swift`
- Modify: `README.md`
- Modify: `README_EN.md`
- Modify: `openspec/changes/shot-video-capture-and-ai-visual-review/tasks.md` (check off all completed tasks)

**Interfaces:**
- Consumes: `MockShotCameraSource`, `DeviceHubWorkbenchView` (`device_hub_item_camera`), `ShotCameraCompanionView` (`shot_camera_companion_root`), `ExtractionCameraPillView` (`extraction_camera_pill`), `ShotVideoPlaybackPanelView` (`history_shot_video_panel`), `AiWorkbenchView`
- Produces: End-to-end dual-simulator (iPad + iPhone) UI test suite proving Mock capture, Companion entry/exit, History video↔curve sync controls, pin/delete video, and HOYI.AI deep review auto-attached contact sheet.

- [x] **Step 1: Write `UITests/HoyiAppUITests/M8ShotVideoCaptureUITests.swift`**

Cover across both iPad landscape and iPhone portrait/landscape:
1. DeviceHub → `.camera` switches to local Mock camera, verifies manual open-camera IP validation rejects public IP and accepts LAN IP, verifies Companion mode entry/exit renders reticle and BLE-paused badge.
2. Extraction screen displays `extraction_camera_pill`, opens framing preview, completes a Mock shot, and persists a linked video clip.
3. History Detail renders `history_shot_video_panel`, toggles `0.5×` speed, nudges offset `±0.5s`, pins clip, and launches "AI 结合画面深度复盘" showing staged contact sheet attachment in composer.
4. AI Settings visual auto-review toggle requires explicit privacy confirmation dialog before enabling.

- [x] **Step 2: Run full SwiftPM unit test suite**

Run: `swift test`
Expected: All test suites PASS (0 failures).

- [x] **Step 3: Regenerate Xcode project and run targeted dual-simulator UI tests**

Run: `xcodegen generate && bash scripts/run_dual_sim_uitests.sh --suite M8ShotVideoCaptureUITests`
Expected: Both iPad and iPhone simulators PASS all tests in `M8ShotVideoCaptureUITests`.

- [x] **Step 4: Sync `README.md` / `README_EN.md`, update OpenSpec tasks, and run strict validation + public safety audit**

Run:
```bash
openspec validate --all --strict --no-interactive
python3 scripts/audit_public_safety.py
```
Expected: `openspec validate` 0 errors / 0 warnings; `audit_public_safety.py` 0 hits. (Explicitly note in docs/commit that real iPhone/iPad camera hardware, USB-C UVC, and physical ESP32-CAM hardware verification remain marked "待真机验收" until tested on physical devices.)

- [x] **Step 5: Commit final tests and docs**

```bash
git add UITests/HoyiAppUITests/M8ShotVideoCaptureUITests.swift README.md README_EN.md openspec/changes/shot-video-capture-and-ai-visual-review/tasks.md
git commit -m "test(uitest): add dual-sim shot video capture UI tests and sync docs"
```
