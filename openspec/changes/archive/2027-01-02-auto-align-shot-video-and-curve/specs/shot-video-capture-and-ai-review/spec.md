## MODIFIED Requirements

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

## ADDED Requirements

### Requirement: On-Device Visual Smart Auto-Alignment & Semantic Anchor Sync
`ShotVideoAutoAligner` SHALL 纯本地离线计算无底手柄中心区域视觉活动包络（帧间运动能量 + 暖棕暗度增量）与遥测曲线活动包络（有秤优先出液流速并计入落杯滞后，无秤回退有效萃取压力与停泵沿）的一维归一化互相关（NCC），输出最佳时间偏移与诚实置信度分档（`high` / `medium` / `low` / `insufficientSignal`）。对高抖动、静态遮挡或过短录像 MUST 诚实拒改；新录片段落盘后仅在未手动调整、置信度为 `high` 且偏移落于安全窗内时非阻塞自动应用；`ShotVideoAlignmentAnchors` SHALL 支持按「当前视频帧 = 曲线首滴 / 停泵」精确反算毫秒偏移，并持久化向后兼容的 `alignmentMethod` 与 `autoAlignConfidence`。

#### Scenario: Visual auto-aligner recovers sub-second offset accurately and rejects camera shake honestly
- **GIVEN** 一组含真实出液起始与停泵断流包络的遥测曲线，以及偏移 `+650ms` 的合成视觉活动序列和另一组全帧剧烈抖动干扰序列
- **WHEN** 调用 `ShotVideoAutoAligner.estimateAlignment`
- **THEN** 有效视频序列 MUST 在 `±100ms` 误差内恢复 `+650ms` 偏移并输出 `high` 置信度；全帧剧烈抖动或静态无变化序列 MUST 诚实返回 `low` 或 `insufficientSignal` 且不得输出自动应用偏移

#### Scenario: Semantic anchor alignment snaps current video frame to telemetry first-drip or pump-stop exactly
- **GIVEN** 某杯历史记录检测到 `firstDripMs = 6400`、`pumpStopMs = 27600`，录像硬件 `videoStartOffsetMs = 400`，用户将视频停在首滴出现的 `6500ms` 画面
- **WHEN** 通过 `ShotVideoAlignmentAnchors.manualAdjustMs` 对齐到曲线首滴
- **THEN** 计算得到的 `manualOffsetAdjustMs` MUST 等于 `-500`，使对齐后 `effectiveVideoStartOffsetMs + 6500 == 6400` 且原子保存后自动清理旧关键帧缓存
