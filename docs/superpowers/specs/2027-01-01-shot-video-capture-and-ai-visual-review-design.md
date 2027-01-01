# OpenHOYI 无底手柄萃取拍摄与 AI 视觉复盘设计方案

- **日期**：2027-01-01
- **状态**：已通过独立架构预审，待最终审阅批准（Ready for Approval）
- **规模**：跨模块项目（`HoyiData` / `HoyiNetwork` / `HoyiAI` / `HoyiApp` / `Config/Info.plist`）
- **关联仓约束**：单 Universal Target 自签边界（iPad + iPhone，iOS 17.0+，Swift 6 严格并发）、`live/` 与 `mock-sandbox/` 物理隔离、零额外 Apple Entitlements、BLE 硬件控制绝对安全隔离。

---

## 1. 目标与背景（Intent & Why）

压力、流速、水温与电子秤净液重遥测能够量化「阻力是否塌陷、流速是否突增」，但无法直观展示**无底手柄底部的真实流态**：预浸泡湿润是否均匀、是否出现甜甜圈效应、粉碗边缘局部通道喷射（spritzing / channeling）、合流偏心、老虎斑层次以及尾段发白（blonding）的准确时机。

本设计为 OpenHOYI 引入**多来源、可演进的无底手柄萃取视频录制与 AI 视觉复盘闭环**：
1. **iPhone 单机萃取**：直接调用本机摄像头静默录制出品过程；
2. **iPad 中控 + iPhone 无线镜头伴侣**：iPad 负责蓝牙控机与曲线监控，局域网联动架在咖啡机旁的 iPhone 自动录拍并回传；
3. **未来可开发摄像头平滑接入**：同一套开放局域网 HTTP 协议（`OpenHOYI Shot Camera v1`）直接承接 ESP32-CAM / 树莓派 / 开源 Wi-Fi 摄像头，同时 iPadOS 17+ 原生兼容 USB-C 外接 UVC 摄像头。

录制完成的视频与单杯萃取记录绑定，支持在历史详情页**与萃取曲线双向同步拖动回放**，并在 **HOYI.AI 深度复盘**中以**遥测时间戳对齐的关键帧拼图 + 异常特写**方式喂给多模态模型，实现「看图 + 看曲线 + 看物理诊断」三位一体的萃取归因。

---

## 2. 目标、非目标与反目标（Goals, Non-Goals & Anti-Goals）

### 2.1 目标（Goals）
- **统一镜头抽象（`ShotCameraSource`）**：本地摄像头（iPhone / iPad / iPad USB-C UVC）、iPhone 无线镜头伴侣、未来开源 HTTP 摄像头共用同一套录制生命周期与时间对齐模型。
- **轻量化无感录拍流程**：仅在开拍前提供构图校准预览（本地实时预览 / 远端按需刷静态快照），萃取中不进行局域网实时推流；支持 App 启动与咖啡机实体键/手拉启动（基于 `0x80` 遥测状态切换）自动启停无声录拍，并覆盖停泵后余滴尾段。
- **精确时间轴对齐与诚实降级**：将视频时间轴与萃取曲线 `elapsedMs` 校准对齐（本机单调时钟对齐、局域网 RTT 中点校准 + 历史页微调兜底）；对越界或未校准片段严格不伪造遥测标注。
- **曲线 ↔ 视频双向同步回放**：在单杯历史详情页中，拖动 `HorizontalChartScrubOverlay` 时视频同步定位到对应时刻；播放视频（含 0.5× 慢放）时曲线游标同步前进。
- **全模型通用的 AI 视觉复盘**：按本杯遥测节点与 `ShotPhysicsDiagnostics` 异常时刻智能抽帧，压印精确遥测标签后生成 **3×3 高清关键帧时间轴拼图**（外加最多 1–2 张通道峰值特写），兼容 OpenAI / Claude / Gemini / DeepSeek Flash 四套视觉协议；HOYI.AI 深度复盘默认自动附带，自动三行快评默认保持纯遥测并留带强隐私门控的可选开关。
- **有界本地留存与孤儿回收**：录像存放于独立防备份目录，默认滚动保留最近 30 段或 1 GiB，超限自动清理最旧未收藏视频而不影响曲线与日志；支持 30 天历史期内的单杯「收藏保留」并与 `ShotHistoryStore` 对账回收孤儿文件。

### 2.2 非目标（Non-Goals）
- **不做萃取中局域网实时图传 / 电子萃取镜**：避免与蓝牙控机争抢射频、消耗电量或引入 WebRTC/MJPEG 推流复杂度。
- **不录制音频**：不新增 `NSMicrophoneUsageDescription` 权限。
- **原始视频不进入 ZIP 备份与 iCloud Drive 同步**：避免破坏轻量备份体积与云盘同步速度。
- **不修改 `ShotHistoryStore` 30 天 / 500 条历史裁剪上限**：永久保存视频统一通过「导出到相册」解决。
- **不依赖 Apple 连续互通相机或 `MultipeerConnectivity`**：前者 iPadOS 不开放，后者为封闭协议不利于未来接开源开发摄像头。
- **首版不强依赖 Gemini Files API 原生视频上传，也不写原生 `multipart/x-mixed-replace` MJPEG 流式解析器**。
- **不新增 Xcode Target / Extension / 付费 Entitlements**。

### 2.3 反目标（Anti-Goals）
- **严禁干扰硬件安全与控机主链路**：任何摄像头权限缺失、对焦失败、Wi-Fi 抖动、远端断连、磁盘满载或视频回传超时，都**绝不能**阻塞或延迟蓝牙萃取启停、急停、`PostStopDripObserver` 或 `ShotHistoryStore` 落盘。
- **严禁 iPhone 伴侣静默偷拍或抢占蓝牙外设**：用户不在全屏伴侣页面时绝不允许局域网触发拍摄或抓拍；进入伴侣模式时 iPhone 绝不能经 `AutomaticConnectionGate` 抢连正在被 iPad 控制的咖啡机或电子秤。
- **严禁撑爆 AI 请求体、失控 Token 或静默上传隐私画面**：绝不把 8–10 张大图塞进单轮请求；自动三行视觉快评在切服务商/改端点/换 Key 时必须自动关闭防静默传图。
- **严禁时间轴错位误导 AI 归因**：绝不在时间偏移越界时静默 `clamp` 截出首尾帧贴错时间戳，也绝不在未校准片段上伪造首滴/通道峰值角标。
- **严禁破坏 Mock 沙盒隔离或真机 1 MB 栈深度底线**：Mock 模式下绝不读写 `live/` 目录或扫描/连接实机局域网相机；新增视图严格保持浅类型树与 `.hoyiTypeBoundary()`。

---

## 3. 硬性约束（Constraints）

1. **平台与签名**：iOS / iPadOS `17.0+`，Swift 6 严格并发，单 Target Universal App（`TARGETED_DEVICE_FAMILY = "1,2"`）。`Config/Info.plist` 复用现有 `NSCameraUsageDescription`、`NSLocalNetworkUsageDescription`、`NSAllowsLocalNetworking = true` 与 `NSPhotoLibraryAddUsageDescription`，仅在 `NSBonjourServices` 中追加 `_openhoyi-cam._tcp`。
2. **安全与零控机边界**：`ShotCaptureCoordinator` 与 `AppAiCoordinator` 一样不持有 BLE 写通道（`GattQueue` / `ExtractionController` 控机句柄），仅单向订阅萃取生命周期事件与只读遥测快照；伴侣模式的 BLE 自动重连暂停由 `AppShellStore` 协同 `AutomaticConnectionGate` 完成；所有远端相机鉴权凭据存入 `CredentialVault`（Live 进 Keychain，Mock 进内存），严禁写入日志、诊断或备份。
3. **沙盒与备份排除**：录像目录置于 `StorageSandbox.shotMediaDirectory`（`<root>/shot_media/`），初始化时经 `hardenBackupExcludedDirectory` 强制设置 POSIX `0o700` 与 `URLResourceValues.isExcludedFromBackup = true`，且严格排除在 `AppBackupSpec`、`CloudDriveSyncSpec` 与 `LanFullSyncPathValidator` 白名单之外。
4. **AI 多模态管线契约**：发往 LLM 的拼图与特写帧必须全部经 `AiAttachmentImages.processImage` 清洗（剥离 100% EXIF/GPS/XMP、转不透明 sRGB JPEG、`<= 1 MiB`），复用现有 `AiAttachmentPolicy.maxAttachmentsPerTurn = 3` 与 `AiPrivateImageVault` 加密存储，并受有效执行模型的视觉能力门禁约束。
5. **UI 与交互规范**：所有按钮实测 `>= 48×48pt`；历史详情横滑读数继续复用 UIKit `HorizontalChartScrubOverlay`（禁止使用 SwiftUI `.simultaneousGesture(DragGesture)`）；横屏左 40% 顶栏控制胶囊数量防省略号截断；iPhone 灵动岛与底部 Home Indicator 安全区不被遮挡；所有用户可见文案保持自然中英文，无内部协议词。

---

## 4. 方案对比与决策（Approaches）

| 维度 | 方案 A（已选定）：开放 `Shot Camera v1` HTTP 协议 + 遥测对齐 3×3 拼图与异常特写 | 方案 B（已淘汰）：Apple `MultipeerConnectivity` + Gemini 原生视频直传 | 方案 C（已淘汰）：HTTP 联动 + 放开限制每轮传 8–10 张独立大图 |
| :--- | :--- | :--- | :--- |
| **iPad ↔ iPhone 联动** | 复用现有 `HoyiNWHTTPServer` + Bonjour + 6 位 PIN/QR + `SyncSigner` HMAC 鉴权 | 苹果私有近场协议，不需路由器但易与 BLE 射频互扰 | 同方案 A，但独立多图方案徒增协议/配额负担 |
| **未来可开发摄像头兼容** | **极佳**：ESP32-CAM / 树莓派实现 5 个 HTTP 接口（或 `/snapshot` 抓拍桥接）即插即用；iPadOS 17+ 原生支持 USB-C UVC | **差**：苹果封闭协议，未来接硬件必须整套重写 | 良好，但缺少统一轻量化桥接 |
| **AI 协议兼容性** | **四协议 100% 通用**（OpenAI / Claude / Gemini / DeepSeek Flash），契合现有 `<= 3` 附件/`<= 1 MiB` 安全上限 | 绑定 Gemini Files API，其他三家体验割裂且违背无状态架构 | 部分中转/模型限制单轮图片张数，易触发 HTTP 400 |
| **视觉 Token 与清晰度** | 1 张 3×3 拼图（每格 ~720px）+ 最多 1–2 张异常特写，成本低且关键时刻够清晰 | 上传整段 MP4 流量与耗时均高 | 成本翻 3–5 倍且逼近 16 MiB 请求上限 |
| **为什么选 A** | 兼顾零额外自签权限、开发摄像头长期开放性、四协议平等与可控成本；缺点是需同一局域网 Wi-Fi，这与咖啡机/iPad 吧台场景完全匹配。 | 放弃：封闭且生态割裂。 | 放弃：成本高且兼容性风险大。 |

---

## 5. 架构与模块设计（Architecture & Components）

```text
+-----------------------------------------------------------------------------+
|                        Extraction Lifecycle (Read-Only)                      |
|  LiveRuntimeBridge / AppShellStore (shotStarted / shotEnded / dripSettled)  |
+-------------------------------------+---------------------------------------+
                                      | fire-and-forget async events
                                      v
+-----------------------------------------------------------------------------+
|               ShotCaptureCoordinator (@MainActor, HoyiApp)                  |
|  - Manages active ShotCameraSource (Local / RemoteHttp / Mock)              |
|  - Pre-brew framing preview (live or on-demand snapshot)                    |
|  - Auto start/stop with post-stop tail + RTT time-offset calibration        |
+-------------------+---------------------------+-----------------------------+
                    |                           |
      Local / UVC   |                           |  LAN Wi-Fi (Shot Camera v1)
                    v                           v
+-------------------------------+   +-----------------------------------------+
| LocalAVShotCameraSource       |   | RemoteHttpShotCameraSource (HoyiNetwork)|
| - AVCaptureSession            |   | - Bonjour _openhoyi-cam._tcp / Manual IP|
| - AVAssetWriter (silent MP4)  |   | - Connects to:                          |
| - iPhone / iPad / USB-C UVC   |   |   (1) iPhone Companion Mode (OpenHOYI)  |
+---------------+---------------+   |   (2) Open Dev Camera (ESP32 / RPi)     |
                |                   +-------------------+---------------------+
                +-------------------+-------------------+
                                    | Verified MP4 + ShotMediaRecord
                                    v
+-----------------------------------------------------------------------------+
|                 ShotMediaStore (Actor, HoyiData/ShotMedia)                  |
|  <sandbox>/shot_media/<shotId>.mp4 + <shotId>.media.json                    |
|  - Bounded rolling cache (default 30 clips / 1 GiB, 30d history reconcile)  |
|  - Excluded from ZIP backup, iCloud Drive, and iOS device backup            |
+------------------+-----------------------------------+----------------------+
                   |                                   |
                   v                                   v
+------------------------------------+  +-------------------------------------+
| History Detail Synced Player       |  | ShotVideoKeyframePlanner &          |
| - AVPlayer (0.5x / 1x)             |  | ContactSheetRenderer (HoyiAI)       |
| - Bidirectional sync with          |  | - Calibrated: <=9 telemetry anchors |
|   HorizontalChartScrubOverlay      |  |   (skip out-of-range, never clamp)  |
| - Manual +/-0.5s offset nudge      |  | - Uncalibrated: uniform V+XX.Xs     |
+------------------------------------+  +------------------+------------------+
                                                           |
                                                           v
                                        +-------------------------------------+
                                        | HOYI.AI Deep Review (default ON)    |
                                        | Auto 3-Line Review (Keychain v2     |
                                        | opt-in OFF, auto-reset on switch)   |
                                        +-------------------------------------+
```

### 5.1 镜头抽象与本地录制（`ShotCameraSource`）

定义统一协议 `ShotCameraSource`（位于 `HoyiApp` 与 `HoyiNetwork` 协作层）：
- `capabilities() async -> ShotCameraCapabilities`（镜头列表、分辨率、是否支持补光灯/对焦锁定、模式 `clip` / `snapshot_bridge`）
- `capturePreviewSnapshot(options:) async throws -> Data`（构图校准用 JPEG 快照）
- `startRecording(request: ShotCameraStartRequest) async throws -> ShotCameraStartAck`
- `stopRecording(request: ShotCameraStopRequest) async throws -> ShotCameraCompletedClip`
- `cancelRecording(clipId: String) async`

三种实现：
1. **`LocalAVShotCameraSource`**
   - 基于 `AVCaptureSession` + `AVAssetWriter`，仅配置视频轨道（无音轨），默认 `720p @ 30fps`（可选 `1080p @ 30fps`），优先 HEVC（`avc1` H.264 兜底），典型 35 秒录像体积约 6–12 MB。
   - 镜头枚举使用 `AVCaptureDevice.DiscoverySession`：在 iPhone/iPad 上暴露可用后置广角/超广角微距/长焦（2×/3×）及前置摄像头；在 iPadOS 17+ 同步包含 `.external`，**插上 USB-C UVC 外接微距摄像头即可直接识别并录制**。
   - 支持点击对焦与 AE/AF 锁定、低中高三档手电筒补光（照亮暗处无底粉碗底部）、画面方向规范化。
   - **iPhone 单机萃取体验**：开启本机录拍后，开拍前可在萃取页展开小窗对构图并锁定焦距；萃取启动时自动收起预览、在后台会话静默录制，顶部/角落仅显示轻量 `REC` 状态胶囊，不遮挡实时曲线与急停按钮。
2. **`RemoteHttpShotCameraSource`**
   - 作为 HTTP 客户端连接局域网内的任意 `Shot Camera v1` 服务端（iPhone 镜头伴侣或开源开发摄像头）。
   - `clip` 模式：萃取开始时发 `POST /v1/camera/start`，结束时发 `POST /v1/camera/stop`（附带尾拍时长）；待服务端封装就绪后，按 `1.5 MiB` 分片（HTTP `Range`）拉取 MP4 并校验 `SHA-256`，落盘后再发 `DELETE` 通知伴侣清理暂存。
   - **`snapshot_bridge` 模式（面向低内存 ESP32-CAM 等开发摄像头）** `[架构决策]`：首版采用**纯有界单次 HTTP 轮询**，不引入 `multipart/x-mixed-replace` MJPEG 流式解析器。萃取开始/结束时先按 best-effort 发送 `POST /v1/camera/start` 与 `/stop`（遇 `404`/`501` 静默忽略，方便极简相机免实现，也允许带补光灯的固件响应开关灯）；萃取期间客户端按 2–5 fps 连续请求 `GET /v1/camera/snapshot`，用客户端收到每帧的真实单调时间戳在本地经 `AVAssetWriter` 封装为标准 MP4，并标记为已校准。
3. **`MockShotCameraSource`**
   - 仅在 `AppRuntimeMode.mock` 下启用：零真实相机权限、零真实网络，按本杯时长即时生成带时间戳与模拟无底粉碗动态图样的轻量化测试 MP4，确保 Mock 模式与双模拟器 UI 测试 100% 可确定性验证全链路。

### 5.2 开放协议：`OpenHOYI Shot Camera v1`（`HoyiNetwork/ShotCamera/`）

#### 服务发现与跨沙盒隔离 `[架构决策]`
- 在 `LanServiceKind` 中新增 `.shotCamera`：
  - Bonjour 服务类型：`_openhoyi-cam._tcp`（同步加入 `Info.plist` 的 `NSBonjourServices`）
  - 默认端口：Live `19735` / Mock `19736`（支持端口占用自动回落临时端口，复用 `HoyiNWHTTPServer`）
  - TXT 记录与现有 `BonjourServiceAdvertiser` / `LanSyncPeerBrowser` 保持一致的跨沙盒隔离字段：`v=1`、`id=<serverId>`、`app=<serverAppId>`、`bt=<release|mock>`、`name=<displayName <= 32B>`、`kind=<iphone_companion|open_camera>`、`mode=<clip|snapshot_bridge>`。客户端强制过滤不匹配的 `bt`（`release` 绝不连接 `mock`）。
- 同步支持**手动添加局域网开发摄像头**（输入 `http://<lan-ip>:<port>` 与可选静态 Bearer Token），严格拦截公网地址（仅允许 RFC1918 私有网段、IPv4 链路本地 `169.254.0.0/16` 与测试环回 `127.0.0.1`）。

#### 鉴权、配对归属与最小权限 `[架构决策]`
- **独立配对、同款体验与零头名冲突**：Shot Camera 维护独立凭据库 `ShotCameraSecretsStore`（独立 Keychain 命名空间，不与 `BeanSyncSecretsStore` 共享 Token，贯彻最小权限，确保相机节点永远无法拿到豆仓/全量同步写权限）。
- **完全对齐现网 `SyncSigner` 请求头**：iPhone 镜头伴侣严格复用现网 `SyncProtocol` 的 HMAC-SHA256 防重放签名头名：`X-Client-Id`、`X-Timestamp-Ms`、`X-Nonce`、`X-Signature`，辅以协议版本头 `X-Camera-Protocol: 1`（彻底避免自造第二套头名）。
- **显式配对路由与二维码契约**（对齐 `BeanShelfSyncServerHost` / `SyncPairingQRCodec`）：
  - `POST /v1/camera/pair/complete`（6 位 PIN 或扫描二维码 `openhoyi://cam-pair?v=1&host=...&port=...&pin=...&sid=...` 一步完成配对并下发设备专属 HMAC `authToken`）
  - `POST /v1/camera/pair/request` + `GET /v1/camera/pair/status/{pairSessionId}`（无 PIN 局域网发现后发起配对，由伴侣端弹窗一键同意）
- **开源开发摄像头轻量鉴权**：
  - `iphone_companion` 强制要求 HMAC 配对，**严禁未鉴权调用**。
  - 用户手动添加的私网 `open_camera` 节点支持静态 `Authorization: Bearer <token>`（存入 `CredentialVault`）；若用户显式留空 Token，允许无鉴权调用（并在设备配置页常驻提示「未设置令牌，仅建议在受信任家庭局域网使用」）。

#### 端点契约汇总

| 方法与路径 | 鉴权要求 | 用途与关键请求 / 响应字段 |
| :--- | :--- | :--- |
| `GET /v1/camera/info` | 公开摘要 / 鉴权详单 | `protocolVersion: 1`, `serverId`, `deviceName`, `kind`, `mode`, `companionActive: Bool`, `state` (`idle`/`recording`/`finalizing`), `lenses`, `supportsTorch`, `batteryPercent?`, `serverTimeMs` |
| `POST /v1/camera/pair/*` | 配对流程专用 | `complete` / `request` / `status/{id}`，同 `BeanShelfSyncServerHost` 防暴力锁与过期机制 |
| `GET /v1/camera/snapshot` | 必鉴权（伴侣需 `companionActive == true`） | 可选 Query：`lens`、`torch`、`focusX`、`focusY`（0..1）；返回 `image/jpeg`（`<= 1 MiB`）与 `X-HOYI-Server-Time-Ms`；伴侣未在全屏伴侣页时硬返回 `409 COMPANION_INACTIVE` |
| `POST /v1/camera/start` | 必鉴权（伴侣需 `companionActive == true`） | 请求：`{ shotId, shotStartedAtMs, maxDurationSeconds, resolution, fps, lens?, torch? }`；响应：`{ clipId, shotId, serverReceivedAtMs, recordingFirstFrameAtMs?, serverRepliedAtMs }` |
| `POST /v1/camera/stop` | 必鉴权（伴侣需 `companionActive == true`） | 请求：`{ clipId, shotId, tailMs }`；响应：`{ clipId, status ("ready"\|"finalizing"), durationMs, sizeBytes, sha256, width, height, fps, codec }`（`finalizing` 时轮询 `GET /v1/camera/clip/{clipId}/status`，最多 10 秒） |
| `GET /v1/camera/clip/{clipId}` & `DELETE /v1/camera/clip/{clipId}` | 必鉴权（App 前台均可服务） | 支持 HTTP `Range: bytes=start-end`（按 `1.5 MiB` 分片拉取，兼容 `HoyiNWHTTPServer` 4 MiB 上限），响应头带 `X-HOYI-File-SHA256`；校验通过后 `DELETE` 清理伴侣暂存 |

#### iPhone 镜头伴侣生命周期、隐私防偷拍与蓝牙防抢连 `[架构决策]`
1. **前台常驻服务 + 全屏伴侣态硬性相机锁**：`_openhoyi-cam._tcp` 纳入 `LanEcosystemCoordinator` 在 App 前台统一托管（与 BeanShelf / Open MCP 一致）。但服务端维护严格状态位 `companionActive`：
   - 仅当用户主动停留在 iPhone 全屏「镜头伴侣」界面时 `companionActive == true`，放行 `/snapshot`、`/start`、`/stop`；
   - 一旦退出全屏伴侣返回其他 Tab（或锁屏/退后台），立即停止当前 `AVCaptureSession` 并置 `companionActive = false`，对任何拍摄/抓拍请求硬返回 `409 COMPANION_INACTIVE`（**100% 杜绝静默偷拍**）；
   - 同时只要 iPhone 端 OpenHOYI 仍在任意前台页面，`/info` 与 `/clip/{clipId}`（下载与确认删除已录完的暂存录像）依然保持可用，保证断线待传录像在 Wi-Fi 恢复后可自动补拉完成。
2. **伴侣模式防 BLE 抢连**：
   - 若本机 iPhone 当前正在运行萃取（`isShotActiveOrUnsettled || isStartingExtraction`），禁止进入镜头伴侣模式并给出明确提示。
   - 进入全屏镜头伴侣模式时，`AppShellStore` 主动暂停本机 `AutomaticConnectionGate` 并断开空闲状态的咖啡机与电子秤蓝牙连接，彻底避免 iPhone 在旁边抢占 iPad 正在控制的单连接 BLE 外设；退出伴侣模式后自动恢复原有自动重连策略（`ShotCaptureCoordinator` 本身依然保持零 BLE 句柄边界）。

#### 时间轴校准规则与容错 `[架构决策]`
- **校准状态枚举 `ShotMediaCalibrationState`**：
  - `calibrated`：满足以下任一条件即视为精确校准：
    1. 本机/USB-C 摄像头（单调时钟同源）；
    2. 局域网 `clip` 模式返回了 `recordingFirstFrameAtMs` 且本次 `/start` 往返时延 `rttMs <= 250 ms`（偏移按中点计算：`clockOffsetMs = ((t1 - t0) + (t2 - t3)) / 2`，`videoStartOffsetMs = (tRec - clockOffsetMs) - shotStartedAtMs`）；
    3. `snapshot_bridge` 模式（控制端以本机收帧时间戳封装）；
    4. 用户在历史详情页手动微调并确认对齐。
  - `uncalibrated`：远端开源相机未返回 `recordingFirstFrameAtMs`，或局域网 `rttMs > 250 ms` 且用户尚未手动确认对齐。
- **暂存补拉与超时熔断**：伴侣端待传暂存池最多保留 5 段未确认录像（24 小时自动过期）；控制端失联时服务端达 `maxDurationSeconds`（默认 180s）自动停录落盘。

### 5.3 萃取生命周期联动与时间尾段

- **触发来源全覆盖**：统一挂载在 `AppShellStore` 观察到的萃取状态切换（覆盖 App 按钮启动曲线与咖啡机实体键/手拉萃取）。
- **停泵余滴尾段**：触发停止后默认延后 `tailMs = 2500 ms`（连秤时对齐 `PostStopDripObserver` 结束，封顶 `8000 ms`）再停录；若尾拍期间立即开始下一杯，立刻截断上一段尾拍并无缝开启新一杯录拍。
- **恢复屏障**：`AppBackupEngine.restoreBackup` 与 Live/Mock 沙盒切换前，强制调用 `ShotCaptureCoordinator.cancelAllForBackupRestore()` 停止一切录制与回传，恢复完成后重载 `ShotMediaStore`。

### 5.4 本地存储、滚动缓存与 30 天历史对账（`HoyiData/ShotMedia/`）

- **目录结构**：`<sandbox>/shot_media/`（`0o700` + `isExcludedFromBackup = true`）：
  - `<shotId>.mp4`
  - `<shotId>.media.json`（原子写入 `DurableFileStore`）
  - `keyframes/<shotId>-sheet.jpg`、`keyframes/<shotId>-detail-<n>.jpg`（派生缓存，可随时删除重建）
- **`ShotMediaRecord` 核心字段**：
  - `schemaVersion: Int`（`1`）
  - `shotId: String`、`clipId: String`
  - `sourceKind: ShotCameraSourceKind`、`sourceDisplayName: String`
  - `createdAtMs: Int64`、`durationMs: Int64`
  - `videoStartOffsetMs: Int64`、`manualOffsetAdjustMs: Int64`（默认 `0`）
  - `calibrationState: ShotMediaCalibrationState`（`calibrated` / `uncalibrated`）、`calibrationRttMs: Int?`
  - `width: Int`、`height: Int`、`fps: Double`、`sizeBytes: Int64`、`sha256: String`
  - `pinned: Bool`（默认 `false`）
  - `transferState: ShotMediaTransferState`（`ready` / `pendingDownload` / `failed`，记录远端 `clipId` 与 `peerId`）
- **滚动清理、收藏边界与孤儿回收（已确认决策 1B）**：
  - **不改动 `ShotHistoryStore` 30 天 / 500 条裁剪规则**。
  - 每次 `ShotMediaStore` 启动、写入新录像或 `AppShellStore.refreshHistory()` 时，以当前 `ShotHistoryStore` 存活 `shotId` 集合为权威对账，**自动回收父记录已过期/已删除的孤儿视频（含已收藏视频）**，杜绝永久磁盘泄漏。
  - UI 在「收藏保留」按钮与存储设置中明确说明：「收藏可在 30 天历史期内免受滚动缓存自动清理；如需永久留存，请导出到相册。」
  - **容量配额与收藏上限**：默认 `maxClipCount = 30`、`maxTotalBytes = 1 GiB`（用户可调）。新录像落盘先按 `createdAtMs` 从旧到新清理 `pinned == false` 视频；若已收藏视频总容量已达配额上限，新收藏操作会被温柔提示并阻止继续收藏（引导先取消部分旧收藏、调大配额或导出到相册），不无限突破磁盘配额。

### 5.5 遥测对齐关键帧抽帧与 AI 视觉管线（`HoyiAI/ShotVideo/`）

#### 智能关键帧规划器（`ShotVideoKeyframePlanner`，纯 Swift 可单测）
按 `calibrationState` 显式分两条路径，彻底杜绝错误标注：

1. **已校准路径（`calibrationState == .calibrated`）**：
   - 计算每个候选物理锚点映射到的视频时间戳 `videoTimeMs = elapsedMs - (videoStartOffsetMs + manualOffsetAdjustMs)`。
   - **严格越界跳过（严禁 `clamp`）** `[架构决策]`：凡 `videoTimeMs < 0` 或 `videoTimeMs > clipDurationMs` 的遥测锚点一律跳过，绝不截出首帧或末帧贴上错误时刻或 `[!]` 通道角标。
   - 锚点优先级：预湿/建压初期 → 首滴 `firstDripSeconds` → 合流（`firstDripSeconds + 3s`）→ 通道异常峰值 `peakChannelSpikeSeconds`（仅 `transientChannelSpikeCount > 0`）→ 高级曲线换段点 → 发白尾段（85%–92%）→ 停泵前（98%）。
   - 相邻锚点间隔 `< 1.2s` 时保留高优锚点；不足 9 帧时在**有效重叠窗口 `[max(0, effectiveOffset), min(shotDurationMs, effectiveOffset + clipDurationMs)]`** 内均匀补齐至最多 9 帧（短于 9 秒的片段动态缩减为 4 或 6 帧）。
   - **异常特写（0–1 张默认，最多 2 张）**：仅当 `peakChannelSpikeSeconds` 落在有效视频区间内时额外截取 1 张高清特写帧（`detail_channel_spike`），总计 1–2 张图，留出第 3 个附件槽位给用户。
   - 每格水印：`#4 16.4s | 8.8bar | 2.1mL/s | 18.2g`（异常格加 `[!]`）。
2. **未校准降级路径（`calibrationState == .uncalibrated`，已确认决策 3A）**：
   - 按视频自身时长 `[0.05 * clipDurationMs, 0.95 * clipDurationMs]` 均匀抽取最多 9 帧，不附带通道峰值特写。
   - 每格水印**仅标注视频自身时间**（如 `#4 V+12.0s`），不压印压力、流速、液重、首滴或 `[!]` 通道角标。
   - 在随附的结构化帧索引与提示词中显式声明 `timelineCalibrated: false`，指令模型结合整体视觉现象与遥测曲线综合参考，**严禁将视频秒数强行按秒硬对齐到遥测异常时刻**。

#### 拼图渲染器（`ShotVideoContactSheetRenderer`）
- `AVAssetImageGenerator`（容差 `150ms`、`appliesPreferredTrackTransform = true`）解码后渲染到不透明 sRGB `CGContext`（3×3 时 `2160×2160`，单格 `720×720` 居中裁剪突出无底粉碗），经 `AiAttachmentImages.processImage` 完成 EXIF/GPS/XMP 剥离与 `<= 1 MiB` JPEG 压缩。

#### AI 消费入口、强隐私门控与视觉判定修复
1. **HOYI.AI 单杯深度复盘（默认开启，可手动移除）**
   - `openAiDeepAnalysis(forShotId:)` 时，若该杯存在就绪视频且当前模型支持视觉，自动加载/生成 3×3 拼图（+ 已校准且有通道峰值时的 1 张特写）预置到输入框附件条，连同带 `dataOnly: true` 边界的帧索引 JSON 一并交由用户确认发送。
   - `AiPromptTemplates` 补充无底手柄视觉复盘准则：结合拼图格号 `#1..#9` 与 `extraction_samples` / `physicsDiagnostics` 归因湿润均匀度、甜甜圈、偏流喷射、鼠尾稳定度与发白时机；并明确要求光线不足/反光/角度遮挡时如实告知，严禁编造视觉结论。
   - 当前模型不支持视觉时，不附图片并给出轻量提示，正常完成遥测深度分析。
2. **自动三行快评附带画面（默认关闭，Keychain v2 强隐私门控 — 已确认决策 2A）**
   - 将 `ShotReviewPreferences` 的 Keychain 授权升级为 **Grant v2**，显式区分 `telemetryAuthorized` 与 `visualAuthorized`（默认 `false`），同时绑定 `(profileId, normalizedBaseURL, credentialEpoch)`。
   - 用户首次打开「自动三行快评附带无底画面」开关时，必须通过独立隐私确认弹窗（明确说明每杯结束后将自动上传本杯无底关键帧拼图至当前快评服务商，无需单次确认）。
   - **自动熔断重置**：一旦用户切换 `shotReviewProfileId`、修改该 Profile 的 `baseURL`、更新/轮换 API Key（`credentialEpoch` 变更）或切换至纯文本模型，系统自动将 `visualAuthorized` 重置为 `false`（并复用既有撤销未确认告警语义，防止从本地 Ollama 切到云端 API 后静默传图）。
   - **DeepSeek `v4-pro` + `deepseek-flash` 视觉门禁修正** `[架构决策]`：`AiWireJSON.ensureVisionAllowed` 改为按实际执行请求的 `(request.profile, effectiveModelId: request.modelId)` 判定视觉能力（而非仅看聊天 Profile 的默认模型），使 DeepSeek 官方用户在聊天选 `deepseek-v4-pro`、自动快评由 `deepseek-flash` 执行时，若主动授权视觉快评也能正常生效。
   - 运行时有界降级：开启视觉快评且满足授权与视觉能力时，停泵与余滴落定后最多等待 `10s` 获取就绪视频并渲染 1 张 3×3 拼图随遥测 JSON 单次发往 `AutomaticShotReviewController`；超时、未拍到或模型无视觉能力时静默降级为纯遥测三行快评，绝不阻塞或报错。

### 5.6 核心 UI 与交互设计

1. **设备中心（`DeviceHubWorkbenchView`）新增「镜头」子项**
   - 归属设备分组（咖啡机 / 电子秤 / **镜头**），维持清晰的两分组导航。
   - 模式切换：`关闭` / `本机摄像头（含 USB-C 外接）` / `无线镜头伴侣（iPhone / 开源摄像头）`。
   - 无线伴侣区块：自动列出同模式 `_openhoyi-cam._tcp` 设备、6 位 PIN/二维码配对、手动添加开源摄像头（局域网 IP + 端口 + 可选 Bearer Token）、测试刷新构图预览与补光灯控制。
   - 「将本机作为无线镜头」入口：点击进入全屏镜头伴侣模式（若本机正在萃取则置灰并提示）。
   - 录拍与存储设置：清晰度（720p 默认 / 1080p）、滚动缓存配额（默认 30 段 / 1 GiB）、当前空间占用与清理未收藏按钮、AI 深度复盘自动附画面（默认开）、自动三行快评附画面（默认关，带独立隐私确认弹窗）。
2. **iPhone「镜头伴侣」全屏界面**
   - 实时取景画面 + 居中无底粉碗圆形参考框；顶部醒目状态徽章（待机 / 正在录拍 `REC 00:18` / 已暂停本机蓝牙防抢连）。
   - 底部大触控条（`>= 48×48pt`）：镜头切换（0.5×/1×/2×/3×）、点击对焦与 AE/AF 锁、补光灯切换、配对码/二维码按钮、退出伴侣按钮。
   - 保持屏幕常亮（空闲温和降亮度省电，退出自动恢复）。
3. **萃取页（`ExtractionView`）轻量入口**
   - 仅当镜头模式开启时展示 1 枚紧凑状态入口（不挤占横屏左 40% 顶栏胶囊配额），点击弹出构图检查浮层（本机实时预览 / 远端按需刷新快照 + 补光灯开关），绝不遮挡急停按钮与主控区。
4. **单杯历史详情页（`HistoryListAndDetailView`）曲线联动播放器**
   - 有录像的杯次在曲线图上方（竖屏）或侧栏/可折叠区（横屏双栏）展示视频播放器。
   - **双向同步**：拖动 `HorizontalChartScrubOverlay` 实时节流定位视频帧；播放视频（支持 `0.5×` / `1×` 慢放切换）时以 ~30 Hz 同步驱动曲线竖向游标；当录像处于未校准状态时显示轻量角标提示可手动微调。
   - 提供时间微调（`±0.5s` 并可保存确认校准）、收藏保留（附 30 天历史期说明）、导出到相册、单独删除视频（保留曲线与笔记）、待拉取录像一键补拉，以及「AI 结合画面深度复盘」主按钮。

---

## 6. 交由实现阶段细化的部分（Left to the Builder）

以下工程细节留待实现计划与编码阶段按既有仓库规范自行敲定：
- 具体 SwiftUI 子视图拆分粒度、`.hoyiTypeBoundary()` 边界位置及双端（iPad 横屏 / iPhone 竖屏与 iPhone 18 Pro Max 横屏）具体间距微调。
- `AVAssetWriter` 具体码率参数、像素缓冲池复用与 `AVPlayer` 节流 seek 阈值调优。
- 实施里程碑与 OpenSpec 变更拆分（推荐分 3 个可独立编译与双端验收的增量里程碑：① `HoyiData` 存储/孤儿回收 + 本机/UVC 录拍 + 历史曲线同步回放；② `HoyiNetwork` `Shot Camera v1` 开放协议 + iPhone 镜头伴侣 + 开源相机接入；③ `HoyiAI` 遥测对齐 3×3 拼图 + HOYI.AI 深度复盘 + Keychain v2 自动视觉快评）。
- 完整单元测试（RTT 时间偏移校准、越界跳过与未校准降级规划器、缓存淘汰与孤儿对账、HTTP 分片与 `SyncSigner` 鉴权、`409 COMPANION_INACTIVE` 门禁、Keychain v2 自动重置、EXIF 剥离）与双模拟器 Mock UI 测试覆盖。
