# Design: m6a-ble-resync-and-metrickit

## Context

- 真实 BLE 现场日志（上游 `g=28` 与 `g=19`）表明：HOYI 咖啡机在萃取进行中重连时，首条 GATT 通知可能前置上一帧残留尾字节（如 `005c` + 13 字节 `0x80` 萃取帧或 `0x83` 设置帧），且萃取中设备可能暂不响应鉴权后的 `0x83` 设置回包，但会持续推送 `0x80` 实时萃取帧。
- 同时，iOS 个人自签版本不接入任何第三方埋点或崩溃收集 SDK，此前 `DiagnosticsExporter.exportZip` 已预留 `crashes/*.json` 与 `exit-reasons.json` 导出结构，但尚未接入苹果系统原生 `MetricKit`（`MXMetricManager`）采集崩溃、卡顿、CPU/磁盘异常、启动异常及进程退出原因计数。

## Decisions

### 1. Part A — BLE 帧边界重同步（`HoyiProtocol/CoffeeDecoder.swift`）
- 保持 `HoyiCodec.decode(_:)` 与 `HoyiCodec.decodeLive(_:)` 100% 不变，避免影响任何离线/黄金向量与既有多层调用方的严格判定语义。
- 新增 `public struct LiveDecodeOutcome<Value: Equatable & Sendable>: Equatable, Sendable`，包含 `result: DecodeResult<Value>` 与 `resynchronized: Bool`（默认 `false`）。
- 新增 `HoyiCodec.decodeLiveResynchronized(_ bytes: [UInt8]) -> LiveDecodeOutcome<HoyiMessage>`：
  1. 先调用 `let first = decodeLive(bytes)`；仅当 `first` 为 `.unknown` 且 `bytes.count > 13` 时才启动后缀扫描（`.valid` 与 `.invalid` 直接原样返回 `resynchronized: false`）。
  2. 遍历 `offset in 1...(bytes.count - 13)`：
     - 仅接受 `0x83`、`0x40` 或 `0x80` 作为候选帧头字节；
     - 若帧头为 `0x80`（萃取帧无 XOR 校验尾），额外要求 `slice.count == 13 && slice[1] == 0x08`（萃取协议头），严防把随机尾字节误判为有效萃取帧；
     - 调用 `decodeLive(slice)`，若返回 `.valid` 则立即返回 `LiveDecodeOutcome(result: candidate, resynchronized: true)`。
  3. 未找到有效帧时返回 `LiveDecodeOutcome(result: first, resynchronized: false)`。

### 2. Part A — 萃取中重连有界上行保活（`HoyiSession/DeviceSession.swift`）
- 新增公开常量 `extractionSyncUplinkGraceMs: Int64 = 1_500` 与 `extractionSyncMinFrames: Int = 2`。
- 在 `DeviceSession.onNotification` 的咖啡机分支：`trackCoffeeDelivery == true` 时改用 `HoyiCodec.decodeLiveResynchronized(bytes)`（否则保持 `LiveDecodeOutcome(result: HoyiCodec.decode(bytes))`）；当 `outcome.resynchronized == true` 时发送诊断 `"coffee frame boundary resynchronized"`（经 `LiveRuntimeBridge` 自动写入 `TraceStore` 的 `session.coffee` 事件）。
- 在 `InitialSynchronization` 增加 `extractionObservedAt: Int64?` 与 `extractionFrames: Int`：当 `state == .synchronizing` 收到 `.extraction` 帧时，除保持既有 `observedUplinkTelemetry = true`、`lastTelemetry = (frame, nowMs)`、`cancelled = true`、`idleAt = nil` 外，首次记录 `extractionObservedAt = nowMs` 并递增 `extractionFrames`。
- 抽取 `private func preserveUplinkReady(_ sync: InitialSynchronization)` 复用既有 `preserveUplinkOnTimeout` 上行保活逻辑：清理 `initialSynchronization`、重置 `pendingPreserveUplinkOnSyncTimeout = false`、置位 `downlinkUnresponsive = true`、发射 `"coffee.downlink_unresponsive.uplink_preserved"`、切入 `.ready`，并在 `ownsInitialization(sync.generation) && state == .ready` 且 `lastTelemetry` 仍新鲜时回放给 `coffeeFrame` / `lastIdle`。
- 在 `tick()` 中位于 `stageDeadline` 超时检查之前：若 `role == .coffee && state == .synchronizing`、`extractionFrames >= extractionSyncMinFrames` 且 `clock() >= firstAt + extractionSyncUplinkGraceMs`，直接调用 `preserveUplinkReady(sync)` 并返回。
- 安全门禁守恒：
  - `downlinkUnresponsive == true` 且尚无 `0x83` 时，`DeviceSession` 与 `LiveRuntimeBridge` 自动阻断所有控制写、远程休眠与探测，仅允许观测实时上行遥测；
  - 后续收到有效 `0x83` 时，`acceptSettings(_:)` 继续校验 `CoffeeFirmwareProfiles.permitsControl`（`1.1.3`–`1.1.6`），合规固件自动清零 `downlinkUnresponsive = false`，不合规固件切入 `.unsupported`；
  - `SYNCHRONIZING` 期间零通知场景（`g=19`）仍严格在 `10_000ms` 触发 `protocolTimeoutReason` 失败，绝不放宽超时底线。

### 3. Part B — 苹果原生 MetricKit 本地诊断（`HoyiDiagnostics` + `HoyiApp`）
- **平台无关纯 Swift 6 领域层（`Sources/HoyiDiagnostics/MetricKitDiagnostics.swift`）**：
  - 定义 `MetricKitDiagnosticKind`（`crash`/`hang`/`cpuException`/`diskWriteException`/`appLaunch`）、`MetricKitDiagnosticEntry` 与 `MetricKitExitCounts` 全部 `Sendable` DTO，可在 macOS `swift test` 中全路径覆测。
  - `MetricKitDiagnosticMapper` 生成确定性 SHA-256 去重指纹（`kind` + 时间桶 + `terminationReason` + 调用栈前缀），经 `CrashSanitizer.redact` 脱敏并有界截断后映射为 `[CrashReportInput]` 与 `[ExitReasonRecord]`。
  - `ExitReasonStore` actor 复用 `DiagnosticsFS`（`0o600` 权限、临时文件 + `F_FULLFSYNC` + 原子 `rename`），将退出原因落盘于 `crashesDirectory/exit_reasons_v1.json`（上限 `maxRecords = 100` / `64 KiB`），并将去重哈希集合落盘于 `metrickit_seen_v1.json`（上限 `256` 条）。
- **Live 沙盒独占桥接（`Sources/HoyiApp/Shell/MetricKitBridge.swift` + `AppShellStore.swift`）**：
  - 使用 `#if canImport(MetricKit)` 订阅 `MXMetricManager.shared`，限制调用栈树 JSON 体积 `<= 24 KiB` 并强制全量脱敏。
  - `AppShellStore.bootstrap()` 仅向 `StorageSandbox.live` 绑定 `MetricKitBridge.shared`，**物理禁止写入 `mock-sandbox/`**；同步在 `exportDiagnosticsZip`、`refreshDiagnosticsStorage` 与 `clearDiagnosticsStorage` 接入 `ExitReasonStore`。

## Risks / Trade-offs

- **无校验 `0x80` 误匹配风险**：通过限制 `decodeLiveResynchronized` 仅在 `first` 为 `.unknown` 且长度 `> 13` 时触发、要求 `0x80` 子切片精确满足 `count == 13 && slice[1] == 0x08`，以及在 `DeviceSession` 中要求至少连续观测 `2` 帧且满 `1_500ms` 宽限期，将单包随机字节误触发概率压至极低。
- **单 Target 与跨端备份边界**：MetricKit 为系统内置框架，无需新增 App Extension、Entitlement 或第 24 组备份偏好；`crashes/` 目录保持在 `AppBackupSpec.excludedArtifacts` 内，绝不混入跨设备备份 ZIP。
- **真机验收边界**：本变更的离线单测与 Mock 验证无法替代物理 HOYI 咖啡机 BLE 萃取重连与 iOS 实机 MetricKit 系统投递，后者须在发布说明与文档中如实标注「待真机验收」。
