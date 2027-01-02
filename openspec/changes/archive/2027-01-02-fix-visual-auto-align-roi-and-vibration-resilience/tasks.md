# Tasks: Self-Locking ROI & Vibration-Resilient Visual Auto-Alignment

- [x] 1. Upgrade `ShotVideoActivityExtractor` with per-frame global AE/flicker subtraction and automatic Top-48 self-locking stream saliency ROI + quiet-background median vibration floor.
- [x] 2. Upgrade `ShotVideoAutoAligner` with uniform-vibration floor subtraction, dual-domain (envelope + transition-edge derivative) NCC, distinct local-peak margin (`>= 2.0s`), and `edgeCorrelation` field.
- [x] 3. Wire zero-PII `shot_video.auto_align` diagnostics in `AppShellStore+ShotCamera.swift` and refine user feedback copy in `ShotVideoPlaybackPanelView.swift` & `ShotVideoAlignmentSheetView.swift`.
- [x] 4. Add real-world vibration-pump + steady-plateau regression tests in `ShotMediaStoreTests.swift`, verify `swift test`, iOS Simulator build, dual-sim `M8ShotVideoCaptureUITests`, Release `arm64` stack-depth audit, OpenSpec archive, safety audit, merge `main`, and publish `v0.14.4`.
