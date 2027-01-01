# Design: 无底手柄萃取拍摄与 AI 视觉复盘

## 1. 架构分层与零控机边界

- **单向只读事件驱动**：`ShotCaptureCoordinator`（`@MainActor`）与 `AppAiCoordinator` 一样不持有 `GattQueue` / `ExtractionController` 等任何 BLE 写句柄，仅接收 `AppShellStore` 推送的只读生命周期事件（`onExtractionStarted` / `onExtractionEnded` / `onPostStopDripSettled` / `cancelAllForBackupRestore`）。任何权限拒绝、对焦失败、Wi-Fi 抖动、磁盘满载或回传失败均不得阻塞或延迟萃取启停、急停、`PostStopDripObserver` 或 `ShotHistoryStore` 落盘。
- **连杯尾拍状态机（`ShotCaptureSessionTracker`，`HoyiData`）**：停泵后默认维持 `2.5s` 尾拍（连秤时对齐 `PostStopDripObserver` 结束，封顶 `8.0s`）。若尾拍期间用户立刻启动下一杯，状态机立即发出 `[.stopCaptureImmediately(prev), .startCapture(next)]`，干净截断前一杯并无丢帧开启下一杯。
- **备份恢复与沙盒切换屏障**：`AppBackupEngine.restoreBackup` 与 Live/Mock 切换前强制执行 `ShotCaptureCoordinator.cancelAllForBackupRestore()`，完成后重载 `ShotMediaStore`。

## 2. `HoyiData` 沙盒隔离存储与 30 天孤儿回收

- **物理隔离与防备份**：`StorageSandbox.shotMediaDirectory`（`<root>/shot_media/`，Live 与 Mock 物理隔离）经 `hardenBackupExcludedDirectory` 设为 POSIX `0o700` 且 `URLResourceValues.isExcludedFromBackup = true`，并排除在 `AppBackupSpec`、`CloudDriveSyncSpec` 与 `LanFullSyncPathValidator` 白名单之外。
- **落盘与滚动缓存**：`ShotMediaStore`（`actor`）对所有 `shotId` 执行 `ShotHistoryStore.isValidShotId` 与符号链接拒绝对检；原子写入 `<shotId>.media.json` 与 `<shotId>.mp4`（派生拼图缓存于 `keyframes/`）。默认配额 `maxClipCount = 30`、`maxTotalBytes = 1 GiB`，超限时按 `createdAtMs` 从旧到新清理 `pinned == false` 录像。
- **收藏配额守卫与孤儿回收**：收藏时若 `pinnedBytes + targetBytes > quota.maxTotalBytes`，抛出 `.pinBudgetExceeded` 阻止无限突破配额；每次启动、写入与 `AppShellStore.refreshHistory()` 时，以 `ShotHistoryStore` 存活 `shotId` 集合调用 `reconcile(survivingShotIds:)`，回收已过期/已删父记录的全部孤儿文件（含已收藏视频）。UI 明确提示收藏仅在 30 天历史期内生效，永久保存走「导出到相册」。
- **手动微调缓存失效**：`updateManualOffset(adjustMs:markCalibrated:forShotId:)` 原子更新偏移、按需将 `calibrationState` 置为 `.calibrated` 并删除旧 `keyframes/<shotId>-*.jpg` 缓存。

## 3. `HoyiNetwork` 开放协议 `OpenHOYI Shot Camera v1`

- **服务发现与跨沙盒隔离**：`LanServiceKind.shotCamera` 注册 `_openhoyi-cam._tcp`（仅此一项追加至 `Config/Info.plist` `NSBonjourServices`），默认端口 Live `19735` / Mock `19736`（支持端口占用回落）。TXT 记录携带 `v`/`sid`/`app`/`bt`/`dn`/`kind`/`mode`，`ShotCameraPeerBrowser` 强制过滤 `bt` 不匹配项（`release` 永不连 `mock`）。手动添加开源相机时经 `ShotCameraLanAddressPolicy` 仅放行 RFC1918、`169.254.0.0/16` 与 `127.0.0.1`，拒绝公网 IP 与公网域名。
- **最小权限鉴权**：`ShotCameraSecretsStore` 使用独立 Keychain 前缀 `shot_camera.v1.*`（绝不共享 `BeanSyncSecretsStore` 令牌）。iPhone 伴侣复用 `SyncSigner` 防重放头（`X-Client-Id`、`X-Timestamp-Ms`、`X-Nonce`、`X-Signature`）及 `X-Camera-Protocol: 1`，提供 `/v1/camera/pair/complete`（6 位 PIN / `openhoyi://cam-pair?v=1&...`）与 `/request` + `/status/{id}`；强制鉴权拒绝未签名请求（`401`）。手动 `open_camera` 支持静态 `Authorization: Bearer <token>` 或显式留空无鉴权（UI 常驻受信任家庭局域网提醒）。
- **防偷拍锁与断线补拉**：`_openhoyi-cam._tcp` 由 `LanEcosystemCoordinator` 在前台统一托管。`ShotCameraServerHost` 维护硬状态位 `companionActive`：仅用户停留在全屏伴侣页时放行 `/v1/camera/snapshot`、`/start`、`/stop`，否则硬返 `409 COMPANION_INACTIVE`；App 在任意前台页仍放行 `/v1/camera/info` 与 `GET/DELETE /v1/camera/clip/{clipId}`（HTTP `Range` 按 `1.5 MiB` 分片拉取并校验 `X-HOYI-File-SHA256`，兼容 4 MiB 包体上限），保障中断暂存（`<= 5` 段、`24h` TTL、单段最长 `180s` 熔断）可自动补拉。
- **伴侣防 BLE 抢连**：萃取中（`isShotActiveOrUnsettled || isStartingExtraction`）禁止进入伴侣模式；进入伴侣模式时 `AppShellStore` 暂停本机 `AutomaticConnectionGate` 并断开空闲咖啡机/电子秤连接，退出自动恢复。
- **时间轴校准与 `snapshot_bridge`**：`ShotCameraTimeCalibration.computeOffset` 按 RTT 中点计算偏移，`recordingFirstFrameAtMs != nil && rttMs <= 250` 判为 `.calibrated`，否则 `.uncalibrated`。低内存 ESP32-CAM 等采用 `snapshot_bridge` 2–5 fps 有界单次 `GET /v1/camera/snapshot` 轮询（best-effort `/start`/`/stop` 宽容 `404`/`501`），控制端用本地收帧时间戳经 `AVAssetWriter` 封装为已校准 MP4。

## 4. `HoyiAI` 关键帧拼图、视觉门禁与 Keychain Grant v2

- **诚实关键帧规划（`ShotVideoKeyframePlanner`）**：
  - `.calibrated` 路径：仅在有效重叠窗 `[max(0, effectiveOffset), min(shotDurationMs, effectiveOffset + clipDurationMs)]` 内映射锚点；**越界锚点一律跳过绝不 `clamp`**，按 `channelSpike > firstDrip > confluence > stageTransition > preWet/blonding/stopTail` 去重（间隔 `< 1.2s` 取高优），在有效重叠窗均匀补足至最多 9 帧（`< 9s` 缩为 `2×2` 或 `3×2`），且仅当 `peakChannelSpikeSeconds` 落于有效窗内时附 1–2 张特写帧；水印标注 `#N XX.Xs | P.Pbar | Q.QmL/s | W.Wg`（异常加 `[!]`）。
  - `.uncalibrated` 路径：在 `[0.05, 0.95] * clipDurationMs` 均匀抽最多 9 帧，`detailFrames = []`，仅压印 `#N V+XX.Xs`，零遥测数值与 `[!]` 角标，并声明 `timelineCalibrated: false`。
- **拼图渲染与隐私清洗（`ShotVideoContactSheetRenderer`）**：`AVAssetImageGenerator`（`150ms` 容差、`appliesPreferredTrackTransform = true`）绘制不透明 sRGB `CGContext`（单格 `720×720` 居中裁切 + CoreText 高对比水印），全部输出经 `AiAttachmentImages.processImage` 剥离 EXIF/GPS/XMP 并压缩至 `<= 1 MiB` JPEG，附 `dataOnly: true` 帧索引 JSON。
- **有效 `modelId` 视觉门禁**：新增 `AiModelPolicy.supportsVision(for:modelId:)`（`deepseekOfficial` 按 `modelId` 判定，其余协议按 `profile.capabilities.supportsVision`），`AiWireJSON.ensureVisionAllowed` 改用 `request.modelId`，使 `deepseek-v4-pro` 聊天配置下由 `deepseek-flash` 执行的自动视觉快评合法放行。
- **Keychain Grant v2 自动视觉快评**：`ShotReviewPreferences` 升级为向后兼容 v1/v2 的 Keychain Grant（v1 读取默认 `visualAuthorized = false`）；v2 绑定 `(profileId, normalizedBaseURL, credentialEpoch)`，首次开启须经独立隐私弹窗确认，切 `shotReviewProfileId`、改 `baseURL`、轮换 Key 或切纯文本模型时自动归零 `visualAuthorized`（保留 `revocationUnconfirmed` 语义）。运行时余滴落定后最多等 `10s` 获取就绪拼图，超时或无视觉能力静默降级纯遥测快评。

## 5. Universal UI、栈安全与验证边界

- **本地/UVC/Mock 源**：`LocalAVShotCameraSource` 仅申请 `.video`（零音频权限），发现列表在 iPadOS 17+ 包含 `.external`（支持 USB-C UVC），HEVC 优先 H.264 兜底；`MockShotCameraSource` 在 `.mock` 下零权限零网络合成测试 MP4。
- **页面与手势**：`DeviceHubWorkbenchView` 增 `.camera`；`ShotCameraCompanionView` 提供全屏取景、粉碗圆形参考框、镜头/对焦/AE-AF 锁/补光灯/QR 与亮屏节能；`ExtractionCameraPillView` 仅在开启时展示且不挤占横屏左 40% 顶栏或遮挡急停；`HistoryListAndDetailView` 的 `ShotVideoPlaybackPanelView` 通过 `LiveExtractionCanvasChart` + UIKit `HorizontalChartScrubOverlay` 双向联动（`0.5×`/`1×`、~30 Hz 同步游标、`±0.5s` 微调）。全部触控目标 `>= 48×48pt`，静态分区边界加 `.hoyiTypeBoundary()`，过 Release `arm64` 栈审（`DEMANGLE_BAILOUTS = 0`，`MAX_DEMANGLED < 12,000`）。
- **验证边界**：SwiftPM 单测与环回集成测试覆盖存储/协议/校准/规划/拼图/Grant v2；双模拟器 XCUITest 覆盖 Mock 录拍、伴侣入口、历史联动与 AI 预置；真实物理相机、USB-C UVC、双实机 Wi-Fi 伴侣与 ESP32-CAM 硬件明确标为「待真机验收」。
