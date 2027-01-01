# Tasks: v0.12.1 音频试听根因修复、设置页 5 分组重构与 AI 复盘全流程收口

## 1. 统一音频会话与双播放器试听修复（`HoyiPresentation` / `HoyiApp`）

- [x] 1.1 在 `Sources/HoyiPresentation/AudioSessionPolicy.swift` 新增纯 Swift `HoyiAudioPlaybackRole`、`HoyiAudioSessionConfig`、`HoyiAudioSessionPolicy`（`zeroVolumeThreshold = 0.03`、`dacLeadInMilliseconds = 35.0`、严禁 `.ambient` 与 `.ambient + .duckOthers`）与 `HoyiAudioSessionLeaseCounter`，并在 `Tests/HoyiPresentationTests/AudioSessionPolicyTests.swift` 补齐单测，运行 `swift test --filter AudioSessionPolicyTests` 验证全绿。
- [x] 1.2 在 `Sources/HoyiApp/Media/HoyiAudioSessionCoordinator.swift` 实现线程安全共享引用计数协调器（`.playback` + `[.mixWithOthers]` / `[.mixWithOthers, .duckOthers]`，仅最后租约归零时停用并通知恢复，提供硬件输出音量 `< 3%` 检测），零新增 Entitlements。
- [x] 1.3 升级 `Sources/HoyiApp/Media/BrewFeedbackAudioPlayer.swift` 与 `Sources/HoyiApp/Media/BrewAcousticSynthPlayer.swift` 为 `@Observable` 并全面接入 `HoyiAudioSessionCoordinator`：移除非法 `.ambient + .duckOthers` 与旧 `.ambient` 会话逻辑；在 `BrewAcousticWaveBank` 补齐 `35 ms` DAC 前导、`0.56–0.68` 无削波振幅、约 `420 ms` 双音预热风铃与 `<= 256 KB` 预算；新增 `previewAcousticRadar()`（`[.firstDrop, .stageSwitch, .shotComplete]`）与 `togglePreview*` / `showZeroVolumeHint`；在 `AppShellStore+V011BaristaPresence.swift` 与 `HoyiAppMain.swift` 绑定跨路试听互斥，运行 `xcodegen generate && swift test --filter HoyiPresentationTests && xcodebuild -quiet -project OpenHOYI.xcodeproj -scheme OpenHOYI-Mock -destination 'generic/platform=iOS Simulator' CODE_SIGNING_ALLOWED=NO build` 验证通过。

## 2. AI 复盘全流程收口与双语文案净化（`HoyiApp`）

- [x] 2.1 重构 `Sources/HoyiApp/AI/AiSettingsSectionCard.swift` 为三段式卡片（① 模型与视觉能力徽章 `支持看图`/`仅文本` + 顾问入口；② 直接外露 `settings_ai_auto_review_toggle` 自动点评总开关 + 下方 `ai_visual_auto_review_toggle` 子开关并保留 Grant v2 隐私确认与撤销红警；③ 全 App 唯一 `ai_deep_review_auto_attach_video_toggle` + 镜头状态与 `settings_ai_open_camera_hub_button`「去配置镜头 →」），按需在 `AppAiCoordinator.swift`、`AppShellStore+ShotCamera.swift` 与 `DeviceHubWorkbenchView.swift` 补齐直达 `.camera` 的路由支撑。
- [x] 2.2 更新 `Sources/HoyiApp/Camera/ShotCameraSettingsView.swift` 移除重复 `shot_camera_auto_attach_ai_toggle` 开关并改为清晰引导文案；更新 `Sources/HoyiApp/History/ShotVideoPlaybackPanelView.swift` 移除重复主按钮 `history_video_ai_review_button`。
- [x] 2.3 升级 `Sources/HoyiApp/AI/AiAutoShotReviewCardView.swift`、 `Sources/HoyiApp/History/HistoryListAndDetailView.swift` 与 `Sources/HoyiApp/Extraction/ExtractionView.swift`（`ExtractionAiCompletionReviewSheet`）：实现动态来源胶囊（`曲线 + 无底画面` / `仅曲线`）、唯一主按钮 `history_ai_deep_analysis_button` 三场景动态文案与出杯弹层录像交接提示；更新 `Sources/HoyiApp/Extraction/PostShotQuickReviewBar.swift` 将「冲后快评 / 保存快评」更名为「个人冲后速记 / 保存速记」（`Quick Tasting Note / Save Note`），保留 UITest 标识；运行 `OpenHOYI-Mock` 模拟器构建验证 0 报错 0 警告。

## 3. 设置页 5 分组自适应重构与音效试听 UI 接线（`HoyiApp`）

- [x] 3.1 重构 `Sources/HoyiApp/Devices/AppSettingsM1View.swift`（按需拆分子视图文件并同步 `xcodegen generate`）为 5 分组骨架（`外观与显示`、`吧台与音效`、`HOYI.AI 顾问`、`同步与备份`、`系统与诊断`）：iPad 横屏/宽屏（`decision.twoPaneAllowed == true`）呈现 `268pt` 左侧边栏（带实时摘要）+ 右侧单组滚动详情；iPhone 竖屏/窄屏呈现分组目录 + `NavigationStack` 二级页并兼容旋转切栏。
- [x] 3.2 在「吧台与音效」详情页集成三路试听按钮（预热提醒、听音辨萃「首滴 → 换段 → 收尾」、出杯鼓励音效），绑定 `@Observable` 实时「正在试听…（点击停止）」态、互斥切换与硬件媒体音量 `< 3%` 原位温和提示横幅；确保全部分区满足 `>= 48×48pt` 触控热区、零 `LazyVGrid` 小按钮组、`.hoyiTypeBoundary()` 浅类型树与双端安全区不遮挡，运行 `OpenHOYI-Mock` 构建验证通过。

## 4. 全量测试、Release 栈深审计、安全审计与 OpenSpec 归档

- [x] 4.1 适配并运行受影响双模拟器 Mock UI 测试：`bash scripts/run_dual_sim_uitests.sh --suite M2SettingsAndBackupUITests,M5bAiWorkbenchUITests,M5cDeviceHubLanUITests,M6bExperienceUITests,M8ShotVideoCaptureUITests`（`--workers 2`），验证 iPad 与 iPhone 18 Pro Max 双端全部通过。
- [x] 4.2 运行全量 SwiftPM 单测 `swift test`、Release `arm64` 构建与 `python3 scripts/audit_release_stack_depth.py`（验证 `DEMANGLE_BAILOUTS = 0` 且 `MAX_DEMANGLED < 12,000`），确认零回退。
- [ ] 4.3 运行 `openspec validate --all --strict --no-interactive` 与 `python3 scripts/audit_public_safety.py` 确认 0 报错 0 警告 0 命中；合并验收完成后归档本 OpenSpec 变更（`openspec archive v0121-audio-preview-settings-ia-and-ai-flow --yes`）并同步更新 `README.md` / `README_EN.md`（如实标注实机静音键混音与蓝牙 DAC 听感为 `待真机验收`）。
