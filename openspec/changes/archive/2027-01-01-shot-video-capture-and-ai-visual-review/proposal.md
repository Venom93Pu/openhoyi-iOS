# Change Proposal: 无底手柄萃取拍摄与 AI 视觉复盘（Shot Video Capture & AI Visual Review）

## Why

压力、流速、水温与电子秤净液重遥测可量化阻力塌陷与流速突增，却无法直接呈现无底手柄底部的真实流态（预湿均匀度、甜甜圈效应、边缘通道喷射、合流偏心、老虎斑与发白时机）。为在不干扰硬件控机安全与零新增付费权限的前提下打通「录拍 → 曲线联动回放 → AI 视觉归因」闭环，需要引入统一的多来源无声录拍、开放局域网相机协议与全模型通用的遥测对齐关键帧复盘能力。

## What Changes

1. **`HoyiData` 隔离媒体存储与状态机**：新增 `StorageSandbox.shotMediaDirectory`（`<root>/shot_media/`，`0o700` + `isExcludedFromBackup = true`，排除出 ZIP 备份、iCloud 与局域网全量同步）、`ShotMediaStore`（默认 30 段 / 1 GiB 滚动淘汰、收藏配额守卫及 30 天 `ShotHistoryStore` 孤儿回收）与纯 Swift `ShotCaptureSessionTracker`（尾拍与连杯无缝截断）。
2. **`HoyiNetwork` 开放协议 `OpenHOYI Shot Camera v1`**：在 `Info.plist` 的 `NSBonjourServices` 仅追加 `_openhoyi-cam._tcp`（Live `19735` / Mock `19736`）；复用 `SyncSigner` HMAC 头与 `bt`/`app` 跨沙盒过滤、独立 Keychain 凭据空间 `ShotCameraSecretsStore`、`409 COMPANION_INACTIVE` 防偷拍锁、`1.5 MiB` `Range` 分片回传、RTT 中点校准及面向 ESP32/树莓派的 `snapshot_bridge` 轮询模式。
3. **`HoyiAI` 关键帧拼图、视觉门禁与 Keychain Grant v2**：新增 `ShotVideoKeyframePlanner`（校准越界跳过不 `clamp`、未校准 `V+XX.Xs` 降级）与 `ShotVideoContactSheetRenderer`（去 EXIF `<= 1 MiB` 3×3 拼图）；修正 `AiWireJSON.ensureVisionAllowed` 按有效 `request.modelId` 判定视觉能力；升级 `ShotReviewPreferences` 为 Grant v2，为可选自动三行视觉快评增加强隐私确认与切换自动熔断重置。
4. **`HoyiApp` Universal 录拍、伴侣与联动回放**：实现本地/USB-C UVC、无线伴侣与 Mock 镜头源，零 BLE 写句柄订阅萃取生命周期；在设备中心新增「镜头」与 iPhone 全屏伴侣（入伴侣暂停本机蓝牙防抢连），历史页实现曲线↔视频双向同步回放与 HOYI.AI 深度复盘自动预置拼图。

## Non-Goals / Out-of-Scope

- 不做萃取中局域网实时图传 / 电子萃取镜，不引入 WebRTC 或原生 MJPEG 流式解析器。
- 不录制音频，不新增 `NSMicrophoneUsageDescription` 或任何额外 Target / Extension / 付费 Entitlements。
- 原始视频不进入 ZIP 备份、iCloud Drive 或局域网全量同步；不修改 `ShotHistoryStore` 30 天 / 500 条裁剪上限（永久保存统一走「导出到相册」）。
- 不依赖 Apple 连续互通相机、`MultipeerConnectivity` 或 Gemini Files API 原生视频上传。

## Capabilities

### New Capabilities
- `shot-video-capture-and-ai-review`: 多来源无底手柄无声录拍、`OpenHOYI Shot Camera v1` 开放局域网协议、沙盒隔离媒体存储、历史曲线双向联动回放及遥测对齐 3×3 拼图 AI 视觉复盘。

### Modified Capabilities
- `m5b-hoyi-ai-advisor`: 修正有效 `request.modelId` 视觉能力门禁（允许 `deepseek-v4-pro` 聊天配置下 `deepseek-flash` 执行视觉快评），并将 `ShotReviewPreferences` 升级为向后兼容的 Keychain Grant v2 视觉自动快评强隐私门禁。

## Impact

- **受影响模块**：`Config/Info.plist`、`HoyiData`、`HoyiNetwork`、`HoyiAI`、`HoyiApp`、`Tests/`、`UITests/HoyiAppUITests`。
- **平台与安全**：维持单 Universal Target（`TARGETED_DEVICE_FAMILY=1,2`，iOS 17.0+，Swift 6），零控机干扰、严格满足 Release `arm64` 栈深度审计（`DEMANGLE_BAILOUTS = 0`，`MAX_DEMANGLED < 12,000`）与 `audit_public_safety.py` 0 命中。
- **验证边界**：本地以 SwiftPM 单测、环回 HTTP 集成测试及 iPad + iPhone 双模拟器 Mock UI 测试验证全链路；实机摄像头、iPad USB-C UVC、真机 Wi-Fi 伴侣及 ESP32-CAM 硬件标注为「待真机验收」。
