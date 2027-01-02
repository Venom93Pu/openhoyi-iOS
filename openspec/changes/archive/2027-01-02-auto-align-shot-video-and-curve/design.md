# Design: Three-Layer Shot Video & Telemetry Auto-Alignment + Zero-Scroll Calibration Studio

## 1. Layer 1 — Capture-Time Hardware Clock & PTS Calibration (`HoyiNetwork`, `HoyiApp/Camera`)
- **Protocol extensions (`ShotCameraProtocol.swift`, `ShotCameraServerHost.swift`)**:
  - Add lightweight read-only route `GET /v1/camera/time` returning `ShotCameraTimeResponse(serverReceivedAtMs, serverRepliedAtMs)` regardless of `companionActive` (zero media/secret exposure).
  - Add optional `recordingFirstFrameAtMs: Int64?` to `ShotCameraStopResponse` and `ShotCameraClipStatusResponse` using backward-compatible `decodeIfPresent` (`nil` for older peers / open cameras).
  - In `ShotCameraServerHost.handleStart`, stamp `repliedAt` right before returning the encoded HTTP response (after `onStateChanged?()`).
- **Min-RTT multi-sample clock probe (`ShotCameraClient.swift`, `RemoteHttpShotCameraSource.swift`)**:
  - `ShotCameraTimeCalibration.selectBestClockSample(_ samples:)` selects the valid sample (`t3 >= t0`) with minimum effective RTT `(t3 - t0) - max(0, t2 - t1)`.
  - `ShotCameraClient.probeClockOffset(endpoint:sampleCount: 3)` probes `GET /v1/camera/time` up to 3 times and returns `nil` silently on 404/501/error for full backward compatibility.
  - `startRecording` uses the min-RTT clock probe when available (falling back to single-POST RTT midpoint), persists `clockOffsetMs` & `rttMs` on the active remote session, and recomputes authoritative `videoStartOffsetMs` during `finalizeRemoteClip` whenever `stopResp.recordingFirstFrameAtMs` (or status) is present — recovering `.calibrated` accuracy even when cold camera startup exceeds `650 ms`.
- **Hardware capture PTS conversion (`LocalAVShotCameraSource.swift`)**:
  - In `appendSample`, compute `captureLagMs` from `CMClockGetTime(CMClockGetHostTimeClock()) - CMSampleBufferGetPresentationTimeStamp(sampleBuffer)` (guarded by `0 <= lag < 2.0s` so external UVC cameras with alternate clocks safely fall back to `0`), stamping `firstFrameWallMs = wallNowMs() - captureLagMs` and forwarding it via `ShotCameraCompletedClip.firstFrameCapturedAtMs`.

## 2. Layer 2 — On-Device Visual Smart Auto-Alignment (`HoyiData`, `HoyiApp/Camera`)
- **Pure deterministic correlation engine (`Sources/HoyiData/ShotMedia/ShotVideoAutoAligner.swift`)**:
  - Consumes uniform `10 Hz` visual activity samples (`timeMs`, `centerMotionEnergy`, `borderMotionEnergy`, `warmDarkDelta`) + `ShotPoint` telemetry + `baselineOffsetMs` + `clipDurationMs`.
  - Builds telemetry activity envelope: prefers scale beverage flow (`scaleFlowHundredths` / finite-difference `beverageHundredthsGram`, shifted `-200 ms` to account for droplet flight & scale filtering); falls back to normalized brewing pressure × flow envelope when no scale is connected.
  - Builds noise-floored visual envelope (`0.78 * normCenterMotion + 0.22 * normWarmDarkDelta`), rejecting short (`< 3.0s`), flat/static, or whole-frame camera-shake clips (`borderMotion >= 0.85 * centerMotion` on majority of active frames) honestly as `.insufficientSignal` / `.lowConfidence`.
  - Sweeps candidate shift deltas in `[-5_000, +5_000] ms` (`100 ms` grid + parabolic refinement snapped to `50 ms`) by overlap-weighted Normalized Cross-Correlation (NCC) with a small tie-breaking proximity prior (`+0.03 * exp(-(d/6000)^2)`).
  - Confidence tiers:
    - `.high`: `ncc >= 0.58 && peakMargin >= 0.08` (eligible for automatic non-blocking post-capture application when `|deltaMs| <= 3_500 && |deltaMs| >= 80`, never overwriting user-edited offsets).
    - `.medium`: `ncc >= 0.42 && peakMargin >= 0.04` (offered for explicit one-tap apply in UI).
    - `.low` / `.insufficientSignal`: never modifies offset; surfaces clear guidance toward semantic anchor alignment.
- **Semantic anchor math (`ShotVideoAlignmentAnchors`)**:
  - Deterministically detects `firstDripMs` (first sustained beverage weight/flow rise or `ShotPhysicsSummary.firstDripSeconds`) and `pumpStopMs` (last `brewing == true` or pressure fall after `>= 3.0 bar`), computing exact `manualOffsetAdjustMs = (anchorShotElapsedMs - currentVideoTimeMs) - videoStartOffsetMs`.
- **Fast sequential extractor (`Sources/HoyiApp/Camera/ShotVideoActivityExtractor.swift`)**:
  - Single-pass `AVAssetReader` (`32BGRA`) downsampling frames at `10 Hz` into center ROI vs border ROI stats off the main actor, zero temp files, zero cloud calls.
- **Backward-compatible metadata (`ShotMediaModels.swift`, `ShotMediaStore.swift`)**:
  - Optional `alignmentMethod: ShotMediaAlignmentMethod?` (`.hardware`, `.visualAuto`, `.anchor`, `.manual`) and `autoAlignConfidence: Double?` decoded via `decodeIfPresent`.

## 3. Layer 3 — Zero-Scroll Calibration Studio UI (`HoyiApp/History`)
- Preserve all existing accessibility identifiers in `ShotVideoPlaybackPanelView` while surfacing alignment method badge, one-tap `智能对齐` (`history_video_auto_align_button`), and `同屏校准` (`history_video_open_calibrator_button`).
- New `ShotVideoAlignmentSheetView` (`.interactiveDismissDisabled(true)`, modular subviews with `.hoyiTypeBoundary()`):
  - Wide iPad landscape: side-by-side video + synchronized mini curve & controls.
  - Compact iPhone portrait: single-screen non-scrolling stack placing video immediately above a `116pt` synchronized mini telemetry curve canvas (`pressure`, `beverageFlow`, `firstDrip`/`pumpStop` markers, live playhead with `HorizontalChartScrubOverlay`), followed by `智能自动对齐`, `当前帧 = 首滴 / 停泵`, `-0.5s / -0.1s / +0.1s / +0.5s`, and `重置 / 完成`.
