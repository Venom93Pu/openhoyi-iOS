## 1. OpenSpec 规格与方案基线

- [x] 1.1 通过 `openspec new change "shot-video-capture-and-ai-visual-review"` 创建变更骨架，完成 `proposal.md`、`design.md`、`specs/shot-video-capture-and-ai-review/spec.md`、`specs/m5b-hoyi-ai-advisor/spec.md` 与 `tasks.md`，同步设计/实施文档并确认 `openspec validate --all --strict --no-interactive` 与 `python3 scripts/audit_public_safety.py` 0 违规。

## 2. `HoyiData` 沙盒媒体存储与连杯状态机

- [x] 2.1 在 `Sources/HoyiData/StorageSandbox.swift` 新增 `shotMediaDirectory`（`0o700` + `isExcludedFromBackup = true`），并确认排除出 `AppBackupSpec`、`CloudDriveSyncSpec` 与 `LanFullSyncPathValidator`。
- [x] 2.2 实现 `Sources/HoyiData/ShotMedia/ShotMediaModels.swift`、`ShotMediaStore.swift`（30 段 / 1 GiB 滚动淘汰、`.pinBudgetExceeded` 收藏配额守卫、30 天 `ShotHistoryStore` 孤儿回收）与 `ShotCaptureSessionTracker.swift`（余滴尾拍与连杯无缝截断）。
- [x] 2.3 编写并跑通 `Tests/HoyiDataTests/ShotMediaStoreTests.swift`（含 Review Focus #5）与 `ShotCaptureSessionTrackerTests.swift`（含 Review Focus #1）：`swift test --filter HoyiDataTests`。

## 3. `HoyiNetwork` 开放协议 `OpenHOYI Shot Camera v1`

- [x] 3.1 在 `Config/Info.plist` 的 `NSBonjourServices` 追加 `_openhoyi-cam._tcp`，更新 `Sources/HoyiNetwork/Core/LanWireIdentity.swift`（`.shotCamera`，端口 `19735`/`19736`）。
- [x] 3.2 实现 `Sources/HoyiNetwork/ShotCamera/` 下的 `ShotCameraProtocol.swift`、`ShotCameraPairingQRCodec.swift`、`ShotCameraSecretsStore.swift`、`ShotCameraPeerBrowser.swift`、`ShotCameraServerHost.swift`、`ShotCameraClient.swift`，并接入 `LanEcosystemCoordinator.swift`（`SyncSigner` 签名头、`409 COMPANION_INACTIVE` 防偷拍锁、`1.5 MiB` `Range` 下载校验、RTT 中点校准与 `snapshot_bridge`）。
- [x] 3.3 编写并跑通 `Tests/HoyiNetworkTests/ShotCameraProtocolTests.swift` 与 `ShotCameraServerAndClientTests.swift`（含 Review Focus #2）：`swift test --filter HoyiNetworkTests`。

## 4. `HoyiAI` 关键帧拼图、视觉门禁与 Keychain Grant v2

- [x] 4.1 实现 `Sources/HoyiAI/ShotVideo/ShotVideoKeyframePlanner.swift`（越界跳过绝不 `clamp`、未校准 `V+XX.Xs` 降级）与 `ShotVideoContactSheetRenderer.swift`（EXIF 剥离 `<= 1 MiB` 3×3 拼图与 `dataOnly: true` 索引）。
- [x] 4.2 修正 `Sources/HoyiAI/Core/AiModelPolicy.swift` 与 `Transport/AiCanonicalWire.swift` 的有效 `request.modelId` 视觉门禁；升级 `ShotReviewPreferences.swift`（Keychain Grant v2 绑定与自动熔断重置）、`ShotReviewWire.swift`、`AutomaticShotReviewController.swift` 与 `AiPromptTemplates.swift`。
- [x] 4.3 编写并跑通 `Tests/HoyiAITests/ShotVideoKeyframeTests.swift`（含 Review Focus #3）与 `ShotReviewVisualAuthorizationTests.swift`（含 Review Focus #4）：`swift test --filter HoyiAITests`。

## 5. `HoyiApp` 统一镜头源、Universal UI 与双向同步回放

- [x] 5.1 实现 `Sources/HoyiApp/Camera/`（`ShotCameraSource`、`LocalAVShotCameraSource` 含 iPadOS 17+ `.external` UVC、`RemoteHttpShotCameraSource`、`MockShotCameraSource`、`ShotCaptureCoordinator`）及 `AppShellStore+ShotCamera.swift` / `AppShellStore.swift` 生命周期、孤儿回收、恢复屏障与伴侣 BLE 暂停。
- [x] 5.2 实现设备中心 `.camera`（`ShotCameraSettingsView`）、全屏伴侣（`ShotCameraCompanionView`）、萃取构图入口（`ExtractionCameraPillView`）与中英文文案；运行 `xcodegen generate && xcodebuild -project OpenHOYI.xcodeproj -scheme OpenHOYI-Mock -destination 'generic/platform=iOS Simulator' build`。
- [x] 5.3 扩展 `LiveExtractionCanvasChart.swift`，实现 `ShotVideoPlaybackPanelView.swift` 并集成至 `HistoryListAndDetailView.swift`（`HorizontalChartScrubOverlay` 双向同步、`0.5×`/`1×`、`±0.5s` 微调），接入 `AppAiCoordinator.swift` 与 `AiSettingsSectionCard.swift`（HOYI.AI 自动预置拼图 + Grant v2 确认弹窗 + `<= 10s` 自动视觉快评降级）。

## 6. 双模拟器 UI 测试、文档同步与发布门禁

- [x] 6.1 新增 `UITests/HoyiAppUITests/M8ShotVideoCaptureUITests.swift`，跑通 `swift test` 与 `xcodegen generate && bash scripts/run_dual_sim_uitests.sh --suite M8ShotVideoCaptureUITests`。
- [x] 6.2 同步 `README.md` 与 `README_EN.md`（明确标注实机相机/USB-C UVC/开源硬件为「待真机验收」），运行 `openspec validate --all --strict --no-interactive`、Release `arm64` 栈深度审计（`DEMANGLE_BAILOUTS = 0`、`MAX_DEMANGLED < 12,000`）与 `python3 scripts/audit_public_safety.py`。
