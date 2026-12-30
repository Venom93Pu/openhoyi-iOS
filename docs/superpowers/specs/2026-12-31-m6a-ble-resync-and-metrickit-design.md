# OpenHOYI iOS / iPadOS M6a 设计文档：BLE 通知帧边界重同步（`#381`）与本地 MetricKit 诊断

> **关联 OpenSpec**：`openspec/changes/m6a-ble-resync-and-metrickit/`  
> **参考基线**：上游 PR `#381`（只读参考，严禁向上游推送）与本仓单 Target Universal 架构（`TARGETED_DEVICE_FAMILY = "1,2"`，iPad 横屏桌面中控 + iPhone 18 Pro Max 全适配）  
> **验收边界**：离线单测与 Mock 模拟器构建可完整覆测协议、状态机与本地诊断落盘导出；**真实 HOYI 咖啡机萃取中 BLE 重连**与 **iOS 实机 MetricKit 系统投递** 须明确标注为 **待真机验收**。

---

## 1. 背景与目标

M6a 包含两个互相独立、零耦合的底层可靠性模块：

1. **Part A — 上游 PR `#381` 字节级对齐（`HoyiProtocol` + `HoyiSession`）**：解决 HOYI 咖啡机在萃取进行中发生 BLE 断线重连时的两类实机故障——（1）首条 GATT 通知携带上一帧截断尾字节导致 `0x80`/`0x83`/`0x40` 首字节失步；（2）萃取期间设备持续推送 `0x80` 上行遥测但暂不回送 `0x83` 设置帧导致 `SYNCHRONIZING` 卡死并在 10 秒后超时断开。
2. **Part B — 苹果原生 MetricKit 本地诊断（`HoyiDiagnostics` + `HoyiApp`）**：在零第三方 SDK、零联网上报、零新增 App Extension/Entitlement 的前提下，通过系统 `MXMetricManager` 本地采集崩溃、卡顿、CPU/磁盘写异常、启动诊断与进程退出原因计数，经 `CrashSanitizer` 脱敏去重后原子落盘并纳入既有诊断 ZIP 导出。

---

## 2. Part A：BLE 通知帧边界重同步与萃取中上行保活

### 2.1 `Sources/HoyiProtocol/CoffeeDecoder.swift`

- **向后兼容红线**：`HoyiCodec.decode(_:)` 与 `HoyiCodec.decodeLive(_:)` 保持 100% 原样不变。
- **新增类型**：`public struct LiveDecodeOutcome<Value: Equatable & Sendable>: Equatable, Sendable`，暴露 `result: DecodeResult<Value>` 与 `resynchronized: Bool`（默认 `false`）。
- **新增接口**：`HoyiCodec.decodeLiveResynchronized(_ bytes: [UInt8]) -> LiveDecodeOutcome<HoyiMessage>`：
  1. 首先运行 `let first = decodeLive(bytes)`；
  2. 若 `first` 不是 `.unknown`（已 `.valid` 或明确 `.invalid`），或 `bytes.count <= 13`，直接返回 `LiveDecodeOutcome(result: first)`；
  3. 仅对 `.unknown` 且长度 `> 13` 的通知，按 `offset in 1...(bytes.count - 13)` 顺序扫描候选帧头：
     - 候选帧头字节必须属于 `{0x83, 0x40, 0x80}`；
     - 切片 `slice = Array(bytes[offset...])`；若帧头为 `0x80`（无 XOR 校验字节），**额外强约束 `slice.count == 13 && slice[1] == 0x08`**（萃取协议头），防止任意噪声被误认为有效萃取帧；
     - 调用 `decodeLive(slice)`，首个返回 `.valid` 的切片立即返回 `LiveDecodeOutcome(result: candidate, resynchronized: true)`；
  4. 全部偏移未命中时返回 `LiveDecodeOutcome(result: first, resynchronized: false)`。

### 2.2 `Sources/HoyiSession/DeviceSession.swift`

- **公开常量**：
  - `public static let extractionSyncUplinkGraceMs: Int64 = 1_500`
  - `public static let extractionSyncMinFrames: Int = 2`
- **重同步接线与诊断**：
  - `onNotification` 的咖啡机分支在 `trackCoffeeDelivery == true` 时改用 `HoyiCodec.decodeLiveResynchronized(bytes)`（否则保持 `LiveDecodeOutcome(result: HoyiCodec.decode(bytes))`）；
  - 当 `outcome.resynchronized == true` 时触发 `diagnostic("coffee frame boundary resynchronized")`，经 `LiveRuntimeBridge` 自动写入 `TraceStore` 的 `session.coffee` 记录。
- **`InitialSynchronization` 与 `preserveUplinkReady(_:)`**：
  - 在 `InitialSynchronization` 新增 `extractionObservedAt: Int64? = nil` 与 `extractionFrames: Int = 0`；
  - `SYNCHRONIZING` 期间收到 `.extraction` 帧时，在保留既有 `observedUplinkTelemetry = true`、`lastTelemetry = (frame, nowMs)`、`cancelled = true`、`idleAt = nil` 的基础上，首次记录 `extractionObservedAt = nowMs` 并递增 `extractionFrames`；
  - 将既有 `preserveUplinkOnTimeout` 的保活切入代码块抽取为 `private func preserveUplinkReady(_ sync: InitialSynchronization)`：清理 `initialSynchronization`、重置 `pendingPreserveUplinkOnSyncTimeout = false`、置位 `downlinkUnresponsive = true`、发射 `"coffee.downlink_unresponsive.uplink_preserved"`、切入 `.ready`，若 `ownsInitialization(sync.generation) && state == .ready` 且 `lastTelemetry` 满足 `TelemetryFreshness.isFresh` 则回放给 `coffeeFrame` / `lastIdle`；
  - 在 `tick()` 中位于 `stageDeadline` 超时分支**之前**检查：若 `role == .coffee && state == .synchronizing`、存在 `extractionObservedAt`、`extractionFrames >= extractionSyncMinFrames` 且 `clock() >= firstAt + extractionSyncUplinkGraceMs`，立即调用 `preserveUplinkReady(sync)` 并返回。
- **硬件安全门禁 100% 守恒**：
  - `downlinkUnresponsive == true` 时，所有控制写、启动、调温、休眠（含远程 MCP 保守休眠）与下行探测均被阻断，仅保留实时上行遥测展示与记录；
  - 后续收到迟到有效 `0x83` 时，`acceptSettings(_:)` 继续执行固件白名单 `1.1.3`–`1.1.6` 校验，合规固件自动清零 `downlinkUnresponsive = false`，越界固件切入只读 `.unsupported`；
  - `SYNCHRONIZING` 期间零通知（`g=19` 场景）仍严格在 `10_000ms` 触发 `"protocol initialization timeout"` 失败；`0xBFFF` 告警掩码、未知写禁自动重发、`F_FULLFSYNC` marker-first 持久化屏障均零修改。

---

## 3. Part B：苹果原生 MetricKit 本地崩溃/卡顿/退出诊断

### 3.1 `Sources/HoyiDiagnostics/MetricKitDiagnostics.swift`（平台无关纯 Swift 6）

- **强类型 `Sendable` DTO**：
  - `MetricKitDiagnosticKind`：`.crash`、`.hang`、`.cpuException`、`.diskWriteException`、`.appLaunch`。
  - `MetricKitDiagnosticEntry`：包含时间戳、应用/系统版本、平台、机型、信号/异常码、终止原因、卡顿毫秒、调用栈摘要与有界原始详情。
  - `MetricKitExitCounts`：覆盖前台与后台异常退出、看门狗、内存资源上限、内存压力、非法访问/指令与持锁挂起退出计数窗口。
- **脱敏与去重映射（`MetricKitDiagnosticMapper`）**：
  - 所有文本字段均经 `CrashSanitizer.redact(...)` 脱敏（清除密钥、令牌、邮箱、本机路径等敏感信息）并施加长度上限；
  - 基于 `kind` + 时间桶 + `terminationReason` + 调用栈前缀计算确定性 SHA-256 去重指纹 `fingerprint(for:)`，确保系统重复投递相同载荷时幂等忽略；
  - 仅对非零异常退出计数生成 `ExitReasonRecord`。
- **原子持久化存储（`ExitReasonStore` actor）**：
  - 使用 `DiagnosticsFS`（`0o600` 权限、临时文件 + `F_FULLFSYNC` + 原子 `rename`），将退出记录落盘于 `crashesDirectory/exit_reasons_v1.json`（上限 `maxRecords = 100` / `64 KiB`），去重指纹集合持久化于 `metrickit_seen_v1.json`（上限 `256` 哈希）；
  - 提供 `recordIfNew(entry:fingerprint:into:)`、`recordExitReasons(_:windowFingerprint:)`、`allExitReasons()`、`storageSummary()` 与 `clearAll()`。

### 3.2 `Sources/HoyiApp/Shell/MetricKitBridge.swift` 与 `AppShellStore.swift`

- **系统订阅与安全边界**：
  - 通过 `#if canImport(MetricKit)` 订阅 `MXMetricManager.shared`，将 `MXDiagnosticPayload`（调用栈树 JSON 严格有界 `<= 24 KiB`）与 `MXMetricPayload.applicationExitMetrics` 转换为上述 DTO 异步写入；
  - **Live 沙盒独占隔离**：`AppShellStore.bootstrap()` 仅向 `StorageSandbox.live` 绑定 `MetricKitBridge.shared`，**严禁向 `mock-sandbox/` 写入任何 MetricKit 载荷**；
  - `exportDiagnosticsZip(...)` 自动透传 `exitReasons: await exitReasonStore.allExitReasons()`，在导出 ZIP 中生成脱敏的 `crashes/*.json` 与 `exit-reasons.json`；`refreshDiagnosticsStorage()` 与 `clearDiagnosticsStorage()` 同步纳入 `ExitReasonStore`。
  - 保持零第三方 SDK、零网络上传、零 App Extension、零新 Entitlement，且 `crashes/` 维持排除于 23 组跨设备备份之外。

---

## 4. 验证矩阵

| 层次 | 覆盖内容 | 执行命令 / 验收口径 |
|---|---|---|
| OpenSpec 门禁 | 变更规格与主规格严格校验 | `openspec validate m6a-ble-resync-and-metrickit --strict --no-interactive` |
| Part A 单测 | `M6aCoffeeResyncTests`（`#381` 黄金向量与坏包）、`M6aMidExtractionReconnectTests`（`g=28` / `g=19` 精确回放）、`M6aLiveBridgeResyncTests`（`TraceStore` + 写阻断 + 流式遥测） | `swift test --filter "HoyiProtocolTests\|HoyiSessionTests\|HoyiBluetoothTests"` |
| Part B 单测 | `M6aMetricKitTests`（5 类映射、敏感信息脱敏、去重幂等、100 条上限与原子落盘、ZIP 导出核验） | `swift test --filter HoyiDiagnosticsTests` |
| 安全审计 | 公开安全与个人身份红线检查 | `python3 scripts/audit_public_safety.py --fast`（推送前全量） |
| 真机验收 | 物理 HOYI 咖啡机萃取中 BLE 断连重连 + iOS 实机系统 MetricKit 投递 | **待真机验收** |
