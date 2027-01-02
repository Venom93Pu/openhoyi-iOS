# shot-video-capture-and-ai-review Specification

## Purpose
定义 v0.12.0 无底手柄多来源无声录拍（本机镜头、iPadOS 17+ USB-C UVC、iPhone 无线镜头伴侣、开放局域网协议 `OpenHOYI Shot Camera v1` 与 Mock 源）、零 BLE 干扰采集生命周期、沙盒隔离媒体存储（`ShotMediaStore`）、历史曲线↔视频双向同步回放，以及遥测对齐 3×3 关键帧拼图与 HOYI.AI 视觉复盘规范。

## Requirements

### Requirement: Unified ShotCameraSource and Zero-BLE-Interference Capture Lifecycle
`ShotCaptureCoordinator` SHALL 通过统一 `ShotCameraSource` 支持本地/iPadOS 17+ `.external` USB-C UVC、局域网 `clip`/`snapshot_bridge` 与 Mock 无声 MP4 录拍（零音频轨道与 `NSMicrophoneUsageDescription`），MUST 不持有 BLE 写句柄且任一相机/网络故障绝不阻塞萃取启停、急停、`PostStopDripObserver` 或落盘；尾拍（`2.5s..8s`）中连杯启动 MUST 立刻截断上杯并开启新杯；备份恢复与沙盒切换前 MUST 取消全部录制；Mock 严禁访问 `live/` 或真实局域网。

#### Scenario: Back-to-back shot during post-stop tail truncates previous clip and starts next cleanly
- **GIVEN** 第一杯萃取已停泵并处于 `2.5s..8s` 余滴尾拍窗口
- **WHEN** 用户在尾拍结束前立即启动第二杯萃取
- **THEN** `ShotCaptureSessionTracker` 与 `ShotCaptureCoordinator` SHALL 立即发出前一杯停录落盘指令并为第二杯启动独立 `shotId` 录制，绝不丢弃第二杯或损坏前一杯文件

#### Scenario: Camera permission denial or LAN drop never delays BLE extraction or emergency stop
- **GIVEN** 已启用本机或无线镜头模式，但相机权限被拒、磁盘写失败或局域网伴侣中途断连
- **WHEN** 用户启动萃取、触发急停或等待停泵余滴落定
- **THEN** BLE 控机、`PostStopDripObserver` 与 `ShotHistoryStore` 落盘 MUST 按原有时序零延迟完成，录拍异常仅降级记录非敏感状态

#### Scenario: Snapshot-bridge open camera muxes calibrated MP4 via bounded HTTP polling
- **GIVEN** 用户配置了 `snapshot_bridge` 开源局域网摄像头（如 ESP32-CAM）
- **WHEN** 萃取开始与结束期间客户端发出 best-effort `/start`、`/stop`（宽容 `404`/`501`）并以 2–5 fps 轮询 `/v1/camera/snapshot`
- **THEN** `RemoteHttpShotCameraSource` SHALL 按本机收帧单调时间戳封装标准无声 MP4 并标记为 `.calibrated`（物理开发摄像头标注为待真机验收）

### Requirement: OpenHOYI Shot Camera v1 Protocol, Privacy Lock, Companion BLE Pause, and RTT Calibration
`HoyiNetwork` SHALL 实现 `_openhoyi-cam._tcp`（仅此一项追加至 `Info.plist` `NSBonjourServices`，端口 Live `19735`/Mock `19736`，过滤跨 `bt` 沙盒），独立 `ShotCameraSecretsStore` 复用 `SyncSigner` 头与 `X-Camera-Protocol: 1`。伴侣端非全屏伴侣页 MUST 对 `/snapshot`/`/start`/`/stop` 硬返 `409 COMPANION_INACTIVE` 且前台保留 `/info`、`/time` 与 `1.5 MiB` `Range` `/clip/{id}`/`DELETE`；入伴侣 MUST 禁萃取中进入并暂停空闲 BLE 自动重连；开源相机仅放行私网 IP。客户端 SHALL 支持轻量多样本 `GET /v1/camera/time` 最小 RTT 时钟校准（对不支持 `/time` 的旧伴侣或开源相机自动回退至 `/start` RTT 中点），并在 `/stop` 或 `/clip/{id}/status` 返回可选 `recordingFirstFrameAtMs` 时补算真实起始偏移；本地与伴侣录拍 SHALL 结合 `CMSampleBuffer` 硬件 PTS 扣除管线延迟，仅有效 RTT `<=250ms` 且存在首帧时间戳时标 `.calibrated`。

#### Scenario: Companion inactive blocks capture with 409 while allowing pending clip download and delete
- **GIVEN** iPhone 镜头伴侣已完成 HMAC 配对并存有一段 `> 3 MiB` 待回传录像，随后用户退出全屏伴侣页回到应用其他前台页面
- **WHEN** 控制端依次请求 `/v1/camera/snapshot`、`/start`、`/stop`、`/info`、`/time` 以及分片 `Range` `GET`/`DELETE /v1/camera/clip/{clipId}`
- **THEN** 抓拍与录停请求 MUST 返回 `409 COMPANION_INACTIVE`，而 `/info`（`companionActive: false`）、`/time`、`1.5 MiB` 分片拉取、SHA-256 校验与 `DELETE` 清理暂存 SHALL 全部成功

#### Scenario: Companion mode blocks entry during active brew and pauses idle BLE auto-reconnect
- **GIVEN** iPhone 处于萃取活跃态或待机空闲态（已配置自动重连咖啡机/电子秤）
- **WHEN** 用户尝试进入或退出全屏「镜头伴侣」模式
- **THEN** 萃取活跃态 MUST 拒绝进入并提示；空闲态进入 SHALL 通过 `AppShellStore` 暂停 `AutomaticConnectionGate` 并断开空闲 BLE 防止抢连 iPad 外设，退出后自动恢复

#### Scenario: RTT midpoint calibration and cross-sandbox Bonjour filtering enforce strict trust boundaries
- **GIVEN** 局域网中存在 `bt=mock` 广播服务、公网手动地址，以及 `rttMs <= 250`、`rttMs > 250` 与缺少 `recordingFirstFrameAtMs` 三类 `/start` 响应
- **WHEN** `ShotCameraPeerBrowser`、`ShotCameraLanAddressPolicy` 与 `ShotCameraTimeCalibration` 处理发现与对齐
- **THEN** Release 端 MUST 忽略 `bt=mock` 服务并拒绝公网主机；仅 `rttMs <= 250` 且返回首帧时间戳时判为 `.calibrated`，其余 MUST 判为 `.uncalibrated`

#### Scenario: Multi-sample min-RTT clock probe and stop-time first-frame fallback recover calibrated alignment
- **GIVEN** 无线伴侣在 `/time` 返回 3 次含一次 Wi-Fi 抖动尖峰的时钟探针样本，且 `/start` 因冷启动超过 650ms 未携带首帧时间，但 `/stop` 补传了 `recordingFirstFrameAtMs`
- **WHEN** `ShotCameraTimeCalibration` 与 `RemoteHttpShotCameraSource` 完成录拍收口
- **THEN** 时钟偏移 MUST 选用最小有效 RTT 样本剔除网络抖动，并基于 `/stop` 补传的 `recordingFirstFrameAtMs` 精确重算 `videoStartOffsetMs` 且在 `rttMs <= 250` 时升级为 `.calibrated`

### Requirement: Sandbox-Isolated Backup-Excluded ShotMediaStore, Rolling Eviction, and Orphan Reconciliation
`StorageSandbox.shotMediaDirectory`（`<root>/shot_media/`）SHALL 强制设置 POSIX `0o700` 与 `isExcludedFromBackup = true`，MUST 物理隔离 Live 与 Mock 且严格排除出 `AppBackupSpec`、`CloudDriveSyncSpec` 与 `LanFullSyncPathValidator`。`ShotMediaStore` SHALL 校验 `shotId` 与防符号链接，默认保留 `30` 段 / `1 GiB` 并按最旧未收藏淘汰；收藏超字节配额 MUST 拒并返回 `.pinBudgetExceeded`；启动与 `refreshHistory()` MUST 对账 `ShotHistoryStore` 回收已过期孤儿文件（含已收藏视频）。

#### Scenario: Rolling cache evicts oldest unpinned clips while preserving newer entries
- **GIVEN** `ShotMediaStore` 配额设为 2 段 / 2000 字节，连续写入 3 段各 800 字节的未收藏录像
- **WHEN** 第 3 段录像通过 `saveClip` 原子落盘
- **THEN** 最旧未收藏录像及其 `.media.json` 与派生关键帧 SHALL 被自动清理，最新 2 段完整保留

#### Scenario: Pin budget guard rejects overflow and 30-day orphan reconciliation reclaims expired pinned clips
- **GIVEN** 已收藏录像占用接近 `maxTotalBytes` 配额上限，随后再收藏新录像导致总收藏超额，且 `ShotHistoryStore` 30 天裁剪移除了旧收藏的父萃取记录
- **WHEN** 调用 `setPinned(true, ...)` 与 `reconcile(survivingShotIds:)`
- **THEN** 超配额新收藏 MUST 抛出 `ShotMediaStoreError.pinBudgetExceeded`；对账执行后已失去父记录的孤儿 `.mp4`/`.media.json`（含已收藏项）MUST 被彻底回收且磁盘零残留

### Requirement: Telemetry-Aligned Keyframe Contact Sheet and HOYI.AI Visual Deep Review
`ShotVideoKeyframePlanner` SHALL 在 `.calibrated` 按物理锚点抽最多 9 帧及 `0–2` 张特写（越界严格跳过不 `clamp`）；`.uncalibrated` MUST 仅均匀压印 `V+XX.Xs`、零遥测/`[!]` 且 `detailFrames = []`。`ShotVideoContactSheetRenderer` MUST 输出去 EXIF `<=1 MiB` JPEG。设置页 `HOYI.AI 顾问` SHALL 统一提供视觉徽章、外露自动点评总开关（`settings_ai_auto_review_toggle`）、Grant v2 视觉子开关及唯一深度附带开关；历史与出杯弹层共用 `history_ai_deep_analysis_button`（动态区分画面/仅曲线）与动态来源胶囊，出杯示录像交接提示，手写条更名「个人冲后速记 / Quick Tasting Note」。

#### Scenario: Calibrated planner skips out-of-range anchors without clamping
- **GIVEN** 一杯 30 秒已校准录像延迟 10 秒开始且仅录 12 秒（覆盖萃取 10s..22s），而 `firstDripSeconds = 5.0`、`peakChannelSpikeSeconds = 25.0` 均落于录制窗口之外
- **WHEN** `ShotVideoKeyframePlanner.plan` 生成关键帧计划
- **THEN** 计划 MUST 跳过 `firstDrip` 与 `channelSpike` 锚点且 `detailFrames` 为空，所有帧的 `videoTimeMs` 严格落于 `[0, 12000]` 并在有效重叠窗均匀补齐，绝不截首尾帧贴错时间戳

#### Scenario: Uncalibrated clip degrades honestly and renderer strips EXIF within 1 MiB
- **GIVEN** 一段标记为 `.uncalibrated` 的合成 MP4 录像
- **WHEN** `ShotVideoKeyframePlanner` 与 `ShotVideoContactSheetRenderer` 规划并渲染拼图
- **THEN** 所有网格仅带 `V+XX.Xs` 水印、`timelineCalibrated == false` 且无通道特写；输出 JPEG MUST 无 EXIF/GPS/XMP 且字节数 `<= 1 MiB`

#### Scenario: HOYI.AI deep review auto-stages contact sheet and degrades on text-only models
- **GIVEN** 某杯历史记录存在就绪录像且默认开启深度复盘自动附带无底关键帧
- **WHEN** 用户点击历史详情页或出杯完成弹层的唯一主按钮 `history_ai_deep_analysis_button`
- **THEN** 视觉模型下按钮 SHALL 显示「含无底画面」并自动将 3×3 拼图（及已校准特写，总附件 `<= 3`）预置到输入框供确认或移除；纯文本模型 MUST 显示「仅曲线」、不附图片并提示纯遥测分析

#### Scenario: Unified HOYI.AI settings cockpit manages auto-review parent/child toggles and single video attach switch
- **GIVEN** 用户打开「设置 → HOYI.AI 顾问」查看模型与自动点评设置
- **WHEN** 用户切换 `settings_ai_auto_review_toggle`、点击 `ai_visual_auto_review_toggle` 或调整 `ai_deep_review_auto_attach_video_toggle`
- **THEN** 界面 SHALL 显示「支持看图 / 仅文本」徽章并直接控制自动三行点评；开启视觉自动点评仍 MUST 弹出 `ai_visual_auto_review_confirm_dialog` 并保留切换服务商/地址/密钥归零与撤销红警；深度复盘附带开关仅保留此处且提供「去配置镜头 →」直达设备中心 `.camera`

#### Scenario: Dynamic source pill, completion video handoff hint, and renamed tasting note stay consistent
- **GIVEN** 萃取完成弹层、历史详情 AI 卡片与萃取页个人打星条处于不同录像/模型状态
- **WHEN** 检查来源胶囊、出杯弹层交接提示与个人打星条文案
- **THEN** 来源胶囊 SHALL 动态呈现「曲线 + 无底画面」或「仅曲线」；出杯弹层有录像时展示清晰交接提示；个人打星条 SHALL 展示「个人冲后速记 / 保存速记」（`Quick Tasting Note / Save Note`）

### Requirement: History Bidirectional Curve-Video Playback and Universal Responsive UI
历史详情页 `ShotVideoPlaybackPanelView` SHALL 通过 `LiveExtractionCanvasChart` 与 UIKit `HorizontalChartScrubOverlay`（禁用 SwiftUI `DragGesture`）实现曲线↔视频双向同步（`0.5×`/`1×`、`±0.5s` 微调、30 天收藏说明、导出、删视频、断线补拉、一键智能对齐与「同屏校准」入口），并移除重复按钮 `history_video_ai_review_button`（统一收口至 `history_ai_deep_analysis_button`）。「同屏校准」工作台 `ShotVideoAlignmentSheetView` MUST 在 iPad 横屏与 iPhone 竖屏单屏内同时呈现视频画面、紧贴同步迷你遥测曲线（含首滴/停泵标记与横滑定位）、一键智能自动对齐、「当前帧 = 首滴 / 停泵」语义锚点与 `±0.1s` / `±0.5s` 精确微调，无需上下滚动对照。设备中心 `.camera` MUST 移除 `shot_camera_auto_attach_ai_toggle` 改为指向「设置 → HOYI.AI 顾问」的引导；伴侣页与萃取构图零遮挡急停与左 40% 顶栏。UI MUST 适配 iPad 11" 与 iPhone 18 Pro Max、`>=48×48pt`、`.hoyiTypeBoundary()` 过 `arm64` 栈审，实机硬件标 `待真机验收`。

#### Scenario: History detail synchronizes chart scrubbing and video playback bidirectionally
- **GIVEN** 在 iPad 11" 横屏或 iPhone 18 Pro Max 竖/横屏打开含就绪录像的历史详情页
- **WHEN** 用户通过 `HorizontalChartScrubOverlay` 横滑曲线、切换 `0.5×` 慢放、点击 `±0.5s` 偏移微调或打开「同屏校准」单屏工作台微调并保存
- **THEN** 横滑 SHALL 节流定位视频对应帧，视频播放 SHALL 同步推动曲线竖向游标，偏移微调与同屏校准 SHALL 原子落盘并刷新关键帧缓存，视频卡片内 MUST 无重复 AI 按钮且页面纵滑手势不被拦截

#### Scenario: Universal layout, touch targets, stack depth, and verification boundaries hold in Mock UI tests
- **GIVEN** 在 iPad 与 iPhone 双模拟器运行 `M8ShotVideoCaptureUITests` 及工程发布审计
- **WHEN** 遍历设备中心 `.camera`、全屏伴侣页、萃取构图浮层、历史播放器、同屏校准工作台与统一 AI 复盘入口
- **THEN** `.camera` MUST 不再显示重复开关 `shot_camera_auto_attach_ai_toggle` 而展示指向「设置 → HOYI.AI 顾问」的引导；全部按钮满足 `>= 48×48pt`、灵动岛/安全区与急停按钮零遮挡、Release `arm64` 栈审（`DEMANGLE_BAILOUTS = 0`, `MAX_DEMANGLED < 12,000`）与 `audit_public_safety.py` 0 违规，真实相机/USB-C UVC/开源硬件明确标注为待真机验收

### Requirement: On-Device Visual Smart Auto-Alignment & Semantic Anchor Sync
`ShotVideoAutoAligner` 与 `ShotVideoActivityExtractor` SHALL 以 4×4 抗混叠降采样提取低分辨率网格，扣除每帧全局自动曝光与白平衡漂移，按全片持续显著度自锁定液柱像素区（兼容横竖屏、偏心机位与旋转录像），扣除背景安静区微震底噪后，融合活动包络与启停跃变导数互相关（NCC）计算偏移与诚实置信度，并记录零 PII 的 `shot_video.auto_align` 诊断事件；对真正全画面无局部对比的剧烈晃动、静态遮挡或过短录像 MUST 诚实拒改；新录片段仅在未手动调整、高置信度且偏移落于安全窗内时自动应用；`ShotVideoAlignmentAnchors` SHALL 支持按首滴/停泵精确反算偏移并兼容持久化。

#### Scenario: Visual auto-aligner recovers sub-second offset accurately and rejects camera shake honestly
- **GIVEN** 一组带蓝牙秤流速遥测或无秤压力×流量遥测的 28 秒萃取曲线，以及真实偏移 `+650ms` / `-450ms` 的有效液柱视觉活动序列、外框等于中心运动的剧烈晃动序列与静态全黑序列
- **WHEN** 调用 `ShotVideoAutoAligner.estimateAlignment`
- **THEN** 有效序列 MUST 在 `±100ms` 误差内恢复偏移并输出对应置信度；剧烈晃动与静态遮挡序列 MUST 诚实返回 `low` 或 `insufficientSignal` 且 `suggestedDeltaMs == 0`

#### Scenario: Self-locking ROI and vibration-floor subtraction align off-center rotated steady-plateau shots
- **GIVEN** 一组 32×32 低分辨率视频网格序列，其中偏心窄液柱仅占约 5% 画面且持续 20 秒平稳出液平台，同时叠加全局自动曝光/闪烁漂移、均匀震动泵微震底噪与 1 秒短时阴影干扰，且真实时间偏移为 `+650ms`
- **WHEN** 经 `ShotVideoActivityGridReducer.reduce` 与 `ShotVideoAutoAligner.estimateAlignment` 计算对齐结果
- **THEN** 算法 MUST 自动锁定偏心液柱区、扣除全局曝光与震动底噪并融合启停导数 NCC，在 `±100ms` 内恢复 `+650ms` 偏移且输出 `high` 置信度与正 `edgeCorrelation`

#### Scenario: Semantic anchor alignment snaps current video frame to telemetry first-drip or pump-stop exactly
- **GIVEN** 某杯历史记录检测到 `firstDripMs = 6400`、`pumpStopMs = 27600`，录像硬件 `videoStartOffsetMs = 400`，用户将视频停在首滴出现的 `6500ms` 画面
- **WHEN** 通过 `ShotVideoAlignmentAnchors.manualAdjustMs` 对齐到曲线首滴
- **THEN** 计算得到的 `manualOffsetAdjustMs` MUST 等于 `-500`，使对齐后 `effectiveVideoStartOffsetMs + 6500 == 6400` 且原子保存后自动清理旧关键帧缓存
