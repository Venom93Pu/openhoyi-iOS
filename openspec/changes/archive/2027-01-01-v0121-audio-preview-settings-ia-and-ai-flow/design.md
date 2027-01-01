# Design: v0.12.1 音频试听根因修复、设置页 5 分组重构与 AI 复盘全流程收口

## Context

`v0.11.0` 引入吧台预热风铃与听音辨萃雷达、`v0.12.0` 引入无底手柄录拍与 AI 视觉复盘后，用户反馈了三类集中体验问题：
1. **新旧音效试听无声或无反馈**：`BrewFeedbackAudioPlayer` 调用非法组合 `AVAudioSession.setCategory(.ambient, options: [.duckOthers])` 触发 `OSStatus -50` 并被 `catch` 吞掉；两套播放器均使用 `.ambient` 在静音键开启时被系统静音，且各自独立开关同一个全局 `AVAudioSession`；`BrewAcousticWaveBank` 预热风铃仅 260ms / 0.26 振幅且无 DAC 唤醒前导，按钮非 `@Observable` 且无零音量提示。
2. **设置页信息过载**：`AppSettingsM1View` 累积 17 张卡片全平铺在双栏长滚页中，缺少清晰分类。
3. **AI 复盘与无底视频心智割裂**：自动单杯点评总开关藏在「供应商与密钥」弹窗中，深度复盘附带无底画面开关同时出现在「设置」与「设备中心 → 镜头」，历史详情页同屏出现视频卡片与 AI 卡片两个重复主按钮且来源胶囊写死「仅曲线数据」，萃取页手写打星条「冲后快评」与 AI 自动三行点评重名。

## Goals / Non-Goals

**Goals:**
- 根治全仓两套音频播放器的会话冲突、非法参数、静音键失效、DAC 吞首音及试听无反馈问题，并新增「听音辨萃」三音序试听。
- 将设置页重构为与 `DeviceHubWorkbenchView` 一致的 5 分组自适应骨架（iPad `268pt` 边栏 + 详情 / iPhone `NavigationStack` 目录），降低认知负荷同时维持浅 SwiftUI 类型树。
- 打通「拍视频去设备 → 镜头，配 AI 去设置 → HOYI.AI 顾问，复盘每杯只认一个主按钮」的单轨心智，完成 18 条双语文案净化。

**Non-Goals:**
- 不修改 BLE 协议帧、控机固件白名单（`1.1.3`–`1.1.6`）、`0xBFFF` 告警掩码、`Unknown` 禁重试或 `F_FULLFSYNC` 持久化屏障。
- 不改动 23 组 `PreferenceGroup`、`AppBackupSpec`、`schemaVersion = 1` 同步契约或 `ai_automatic_shot_review_attempts_v1.json` 账本格式。
- 不新增任何 App Target、Extension、Apple Entitlements、第三方埋点或麦克风权限。

## Decisions

### 1. 音频会话统一与试听交互（`HoyiPresentation` + `HoyiApp/Media`）
- **纯 Swift 策略层（`Sources/HoyiPresentation/AudioSessionPolicy.swift`）**：
  - 定义 `HoyiAudioPlaybackRole`（`.acousticCueMix` / `.encouragementDuck`）、`HoyiAudioSessionConfig`（强制 `category == "playback"` 与 `mixWithOthers == true`，仅 `.encouragementDuck` 启用 `duckOthers == true`，静态杜绝 `.ambient + .duckOthers` 非法组合）、`HoyiAudioSessionPolicy`（`zeroVolumeThreshold: Float = 0.03`、`dacLeadInMilliseconds: Double = 35.0`）与纯 Swift 引用计数 `HoyiAudioSessionLeaseCounter`。
  - 通过 `Tests/HoyiPresentationTests/AudioSessionPolicyTests.swift` 在无音频硬件环境下完整验证合法组合、重叠租约防提前停用、零音量阈值与 35ms 前导常量。
- **共享运行时协调器（`Sources/HoyiApp/Media/HoyiAudioSessionCoordinator.swift`）**：
  - 以 `OSAllocatedUnfairLock` 保护 `HoyiAudioSessionLeaseCounter`，统一操作 `AVAudioSession.sharedInstance()`。
  - `acquire(ownerId:role:)` 应用合法 `.playback` + `[.mixWithOthers]` 或 `[.mixWithOthers, .duckOthers]` 并 `setActive(true)`：静音键开启时试听与吧台提醒仍可发声，同时不中断后台音乐/播客，零新增权限。
  - `release(ownerId:)` 仅在最后一个活跃租约归零时执行 `setActive(false, options: [.notifyOthersOnDeactivation])`，杜绝两套播放器互撕会话。
  - 提供 `currentOutputVolume()` / `isHardwareOutputVolumeMuted()` 读取 `AVAudioSession.sharedInstance().outputVolume < 0.03`，供试听按钮在硬件媒体音量为静音时原地弹出温和提示（不弹窗阻断播放）。
- **两套播放器与波形升级**：
  - `BrewFeedbackAudioPlayer` 与 `BrewAcousticSynthPlayer` 均升级为 `@Observable @MainActor`，暴露 `isPlaying`、`activePreviewKind`（`.preheatReady` / `.acousticRadar`）、`showZeroVolumeHint` 及 `onBeforePreviewStart` 互斥钩子（在 `HoyiAppMain` 互相绑定停播，点击新试听即停旧试听，再点同按钮即停播）。
  - 保留 `BrewAcousticSynthPlayer` 既有的共享锁单调序号 `enqueuedSeq`/`lastHandledSeq` 竞态防线。
  - `BrewAcousticWaveBank.renderWav` 前置 `35 ms` 静音 DAC 唤醒前导，将合成振幅由 ~`0.24` 提升至清晰温润且不削波的 `0.56–0.68`（峰值仍钳位 `<= 0.90`，余弦淡入淡出 `>= 15 ms`），预热风铃加长至约 `420 ms` 双音（A5 → E6），纯内存预算放宽至 `<= 256 KB`（9 组总长约 `2.0 s` / `~182 KB`）。
  - 新增 `previewAcousticRadar()` / `togglePreviewAcousticRadar()` 顺序播放 `[.firstDrop, .stageSwitch, .shotComplete]`（首滴 → 换段 → 收尾），并经 `AppShellStore+V011BaristaPresence.swift` 暴露统一试听切换接口。

### 2. AI 复盘全流程收口与双语文案净化（`HoyiApp/AI` / `Camera` / `History` / `Extraction`）
- **设置页 `HOYI.AI 顾问` 三段式驾驶舱（`AiSettingsSectionCard.swift`）**：
  1. **① 模型与顾问入口（`settings_ai_section`）**：展示当前供应商与模型、显式视觉能力徽章（`支持看图` / `Vision Ready` 或 `仅文本` / `Text Only`）、思考强度选择器（`settings_ai_reasoning_picker`）及打开顾问/供应商与密钥/用量统计按钮。
  2. **② 出杯后自动三行点评**：直接外露父开关 `出杯后自动生成三行点评`（`settings_ai_auto_review_toggle`），直接调用 `AppAiCoordinator.enableAutoShotReview` / `disableAutoShotReview`（若需密钥但缺失则原位提示并提供直达「供应商与密钥」入口；保留 `revocationUnconfirmed` 持久告警红条）；紧跟下方子开关 `自动点评附带无底关键帧`（`ai_visual_auto_review_toggle`，默认关闭，受父开关与视觉能力门控，开启前强制弹出 `ai_visual_auto_review_confirm_dialog` 并沿用 Keychain Grant v2 变更自动重置护栏）。
  3. **③ 深度复盘与无底视频联动**：全 App 唯一一处开关 `深入复盘时自动附带无底关键帧`（`ai_deep_review_auto_attach_video_toggle`，默认开启，说明预置 3×3 拼图发送前可点 × 移除），搭配当前镜头状态行与 `去配置镜头 →` 按钮（`settings_ai_open_camera_hub_button`），经 `AppShellStore+ShotCamera.swift` + `DeviceHubWorkbenchView.swift` 的定向路由状态直达设备中心 `.camera`。
- **移除重复入口与统一单轨 CTA**：
  - `ShotCameraSettingsView.swift` 移除重复的 `shot_camera_auto_attach_ai_toggle` 开关，替换为单行清晰引导文案（及可选跳转「设置 → HOYI.AI 顾问」按钮），确立「设备管拍、设置管 AI」职责边界。
  - `ShotVideoPlaybackPanelView.swift` 移除底部重复大按钮 `history_video_ai_review_button`，播放器专注回放、`0.5×`/`1×`、`±0.5s` 微调、收藏、导出与删视频。
  - `AiAutoShotReviewCardView.swift` 新增默认向后兼容参数 `hasShotVideo`、`activeModelSupportsVision`、`showVideoHandoffHint`：
    - 来源胶囊动态呈现 `曲线 + 无底画面` / `Curve + Video` 或 `仅曲线` / `Curve Only`（不破坏 `ShotReviewAttemptsStore` 上游 JSON Schema）；
    - 唯一主按钮 `history_ai_deep_analysis_button` 按三场景动态文案：`用 HOYI.AI 深度复盘（含无底画面）` / `用 HOYI.AI 深度复盘（仅曲线 · 当前模型不支持看图）` / `用 HOYI.AI 深度复盘`；
    - 出杯完成弹层（`ExtractionView.swift` 的 `ExtractionAiCompletionReviewSheet`）开启 `showVideoHandoffHint: true`，有录像时在主按钮上方提示本杯已保存无底录像及预置/降级行为。
  - `PostShotQuickReviewBar.swift` 更名为 `个人冲后速记` / `Quick Tasting Note` 与 `保存速记` / `Save Note`，保留既有 UITest 标识 `post_shot_quick_review_bar` / `quick_review_save_button`。

### 3. 设置页 5 分组自适应导航（`HoyiApp/Devices/AppSettingsM1View.swift`）
- 定义 5 枚举分组 `SettingsCategory`（`.appearance`、`.barSound`、`.aiAdvisor`、`.syncBackup`、`.systemDiagnostics`），与 `DeviceHubWorkbenchView` 保持同一导航范式：
  - **宽屏 / iPad 横屏（`decision.twoPaneAllowed == true`）**：左侧固定 `268pt` 分组边栏（每项含图标、分组名与一行实时状态摘要，触控高度 `>= 48pt`）+ `HoyiHairlineDivider(axis: .vertical)` + 右侧按选中分组切换的独立滚动详情区（仅挂载当前分组视图，显著降低 SwiftUI 首帧与类型树深度）。
  - **窄屏 / iPhone 竖屏（`decision.twoPaneAllowed == false`）**：`NavigationStack` 根页展示 5 项分组目录卡，点击推入对应分组二级详情页；`onChange(of: decision.twoPaneAllowed)` 切回宽屏时同步最后选中分组并清空导航栈。
- **分组内容映射**：
  1. `外观与显示`：深色/风格/4 色板、壁纸与遮罩、独立字号（保留 Preview/Apply 未保存状态）、语言切换、导航栏显隐。
  2. `吧台与音效`：声音与试听反馈卡（零音量警告条、预热就绪提醒 + `试听预热提醒`、听音辨萃 + `试听萃取轻音（首滴 → 换段 → 收尾）`、出杯鼓励音效 + `试听鼓励音效`、触觉反馈）+ 吧台临场与显示卡（冲煮头热透、OLED 护眼暗屏与放杯唤醒、曲线平滑显示、保持屏幕常亮）。
  3. `HOYI.AI 顾问`：三段式 `AiSettingsSectionCard` 详情页。
  4. `同步与备份`：局域网 Wi-Fi 全量增量同步、iCloud 云盘同步、手动/自动 5 份 ZIP 备份与 `PERMISSION_LOST` 横幅、局域网生态快捷卡。
  5. `系统与诊断`：运行模式（Live / Mock 物理隔离）、诊断日志包导出。
- 严格执行浅类型树规范：将 5 个详情页拆分为独立私有子视图，每个静态分区边界加 `.hoyiTypeBoundary()`，固定小按钮组零 `LazyVGrid`，保留所有既有控件 `accessibilityIdentifier` 并补充各分组入口标识供双模拟器 UI 测试导航。

## Risks / Trade-offs

- **既有 UITest 导航路径变更**：`M2SettingsAndBackupUITests`、`M5bAiWorkbenchUITests`、`M6bExperienceUITests`、`M8ShotVideoCaptureUITests` 原先假设所有设置卡片在同一长滚视图中且 `ShotVideoPlaybackPanelView` 含 `history_video_ai_review_button`。缓解方式：为 5 个分组提供确定性 `accessibilityIdentifier`（兼顾 iPad 边栏点击与 iPhone 目录 push），在集成阶段同步更新测试导航辅助并全量跑通受影响双模拟器套件。
- **WAV 内存体积随 35ms 前导增长**：9 组提示音补齐 35ms 前导与 420ms 风铃后约 `182 KB`，略超原 `150 KB` 上限但仍远低于 1 MB（设定 `<= 256 KB` 上限即可兼顾瞬态不吞音与极低常驻内存）。
- **`.playback` 与后台音乐协同**：虽通过 `[.mixWithOthers]` / `[.mixWithOthers, .duckOthers]` 与引用计数精准释放规避打断音乐，但不同蓝牙耳机/扬声器的闪避恢复速度仍需在实体 iPhone/iPad 上完成听感验收。

## Verification Boundaries

| 验证域 | 自动化手段 | 验收状态口径 |
|---|---|---|
| `HoyiAudioSessionPolicy` / `HoyiAudioSessionLeaseCounter`（合法组合、零 `.ambient`、租约防早关、`< 3%` 阈值、`35 ms` 前导） | `swift test --filter AudioSessionPolicyTests` 及全量 `swift test` | SwiftPM 单测全覆盖 |
| iPad 横屏 `268pt` 边栏 + iPhone 18 Pro Max 竖屏 `NavigationStack` 5 分组设置、试听按钮播放态、HOYI.AI 三段式开关与 Grant v2、历史唯一 AI 按钮、镜头页去重、速记更名 | `bash scripts/run_dual_sim_uitests.sh --suite M2SettingsAndBackupUITests,M5bAiWorkbenchUITests,M5cDeviceHubLanUITests,M6bExperienceUITests,M8ShotVideoCaptureUITests`（`--workers 2`） | 双模拟器 Mock UI 已验 |
| SwiftUI 类型栈深、OpenSpec 严检与公开仓安全审计 | `python3 scripts/audit_release_stack_depth.py`（`DEMANGLE_BAILOUTS = 0`, `MAX_DEMANGLED < 12,000`）、`openspec validate --all --strict --no-interactive`、`python3 scripts/audit_public_safety.py` | 强门禁 0 违规 |
| 实机静音键开启时试听与提醒发声、不中断第三方音乐/播客混音与闪避恢复、蓝牙音箱/扬声器 35ms DAC 起音听感、真实硬件媒体音量 `< 3%` 触发 | 实体 iPhone / iPad + 蓝牙音频实测 | **`待真机验收`** |
