# Design: Plan B — Tap-to-Pin Remembered Stream ROI, 48×48 Auto Grid, Causality Bounds & Weight-Derived Outflow Mini Curve

## 1. Display-to-Pixel Coordinate Mapping & Remembered `ShotVideoStreamRoi`
- `ShotVideoStreamRoi` (`centerX`, `centerY`, `halfExtent = 0.08`, i.e., `16% × 16%` box) is expressed in **displayed (user-visible) video image coordinates** `(0...1, 0...1)` excluding letterbox/pillarbox black bars.
- `ShotVideoRoiCoordinateMapper` (pure math in `HoyiData`) deterministically converts:
  - SwiftUI container tap point `(x, y)` inside `.resizeAspect` viewport -> normalized displayed image `(u, v)` and back to overlay `CGRect`.
  - Displayed ROI rectangle `[u - r, u + r] × [v - r, v + r]` -> normalized raw sensor pixel rectangle `[rawMinX...rawMaxX] × [rawMinY...rawMaxY]` by inverting `normalized(preferredTransform) • rotation(displayRotationDegrees)`.
- `ShotCaptureCoordinator` persists `[String: ShotVideoStreamRoi]` keyed by `sourceKind.rawValue` inside local non-backed-up `shot_camera_v1` (`stream_alignment_rois_json`), keeping the 23 `PreferenceGroup` cases and backup/sync schemas untouched.

## 2. Dual-Mode Single-Pass Extractor (`ShotVideoActivityExtractor` + `ShotVideoActivityGridReducer`)
- **Pinned ROI mode**: inside one `AVAssetReader` pass (`10 Hz`, capped at `1,500` frames / 2.5 min), samples a high-resolution `16×16` (`256`-cell, `2×2` box-averaged) fine grid strictly inside the mapped raw ROI box (giving ~`19×11 px` resolution on `1080p`, 10× sharper than `32×32`) plus a `24×24` coarse grid strictly outside the box for global AE/AWB median subtraction and `[50%..90%]` background vibration/shake floor estimation.
- **Full-frame auto mode**: samples `48×48` (`2,304` cells, `2×2` box-averaged = `9,216` reads/frame, 44% faster than `32×32 × 4×4`), uses a delayed `1.0s..2.2s` quiet baseline (on clips `>= 4.0s`) to skip tap-start motion, weights warm espresso contrast (`absLumaShift + 1.15 * warmGain`), suppresses cells already moving during `0..2.2s`, and locks onto compact **Top-16** (`~0.75%` of frame).
- **Graceful tripod-moved fallback**: when a remembered ROI exists for `sourceKind`, `AppShellStore` tries pinned ROI first; if it fails to reach `.high` / `.medium` (e.g., phone tripod moved), it automatically falls back to full-frame `48×48` auto mode and records `roi = "pinned" | "pinned_fallback_auto" | "auto"` in zero-PII `shot_video.auto_align` diagnostics.

## 3. Physical Causality Bounds, Edge Gate & DiFluid Mini-Curve Outflow
- `ShotVideoAutoAligner.estimateAlignment` accepts `isHardwareCalibrated: Bool = false` and emits `envCorrelation: Double`:
  - Hardware-calibrated clips: restrict search delta to `±2,000 ms`, enforce `effectiveOffsetMs ∈ [-1,000, +3,500] ms`, and apply a centered `±1,500 ms` hardware prior (`0.035`).
  - Enforce mandatory `edgeCorrelation` floors: `.high` requires `edgeCorrelation >= 0.30`; `.medium` requires `edgeCorrelation >= 0.22` (low-edge spurious humps return `.low` with `suggestedDeltaMs = 0`).
- `ShotVideoAlignmentAnchors.outflowSeries(points:)` returns smoothed cup outflow (`scaleFlowHundredths` if active, else centered derivative of `beverageHundredthsGram` / `weightHundredthsGram` when net yield `>= 2.0 g`, else `machineFlow`) so `ShotVideoSyncMiniCurveView` renders accurate cup outflow for DiFluid and other weight-only Bluetooth scales.
