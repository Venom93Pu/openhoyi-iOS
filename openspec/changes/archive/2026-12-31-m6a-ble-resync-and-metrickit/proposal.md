# Proposal: m6a-ble-resync-and-metrickit

## Why

在 M5g 完成历史对账与 AI 元数据收口后，M6a 聚焦两项面向真机稳定性与现场排障的基础设施升级：
1. **BLE 通知帧边界失步与萃取中重连恢复（对齐上游 PR `#381`）**：当 HOYI 咖啡机在萃取过程中发生 BLE 重连时，首包 GATT 通知可能携带前帧截断尾字节（例如 `005c` 后紧跟完整 `0x80` 或 `0x83` 帧），且设备在萃取期间可能暂不回复 `0x83` 设置帧。若不执行边界重同步并在确认连续萃取上行流后有界进入只读上行保活态，连接将卡在 `SYNCHRONIZING` 并于 10 秒后超时失败，导致实时曲线中断。
2. **苹果原生 MetricKit 本地崩溃、卡顿与异常退出诊断**：在零第三方 SDK、零联网上报与单 Target 自签边界下，需要将系统 `MXDiagnosticPayload` 与 `MXMetricPayload.applicationExitMetrics` 落盘到本地脱敏崩溃/退出存储并纳入既有诊断 ZIP 导出，补齐真机后台/看门狗/OOM 异常排障闭环。

## What Changes

- **Part A — 上游 PR `#381` BLE 帧边界重同步与萃取中上行保活**：
  - 在 `Sources/HoyiProtocol/CoffeeDecoder.swift` 新增 `LiveDecodeOutcome` 与 `HoyiCodec.decodeLiveResynchronized(_:)`，保持 `decode(_:)` 与 `decodeLive(_:)` 100% 字节行为不变。
  - 在 `Sources/HoyiSession/DeviceSession.swift` 接入 `decodeLiveResynchronized` 与 `"coffee frame boundary resynchronized"` 诊断，增加 `extractionSyncUplinkGraceMs = 1_500`、`extractionSyncMinFrames = 2` 及 `preserveUplinkReady(_:)` 提前进入上行保活态（`downlinkUnresponsive = true`，阻断控制写，迟到有效 `0x83` 自动恢复；零通知仍于 10 秒超时失败）。
  - 新增 `M6aCoffeeResyncTests`、`M6aMidExtractionReconnectTests`（完整复现上游 `g=28` / `g=19` 向量）与 `M6aLiveBridgeResyncTests`。
- **Part B — 苹果原生 MetricKit 本地崩溃/卡顿/退出诊断**：
  - 在 `Sources/HoyiDiagnostics/MetricKitDiagnostics.swift` 新增平台无关 Swift 6 DTO、`MetricKitDiagnosticMapper`（SHA-256 去重与 `CrashSanitizer` 脱敏）及 `ExitReasonStore` actor（`0o600` + `F_FULLFSYNC` 原子落盘，上限 100 条 / 64 KiB + 256 条去重哈希）。
  - 在 `Sources/HoyiApp/Shell/MetricKitBridge.swift` 与 `AppShellStore.swift` 接入仅限 Live 沙盒的 `MXMetricManager` 订阅（严禁写入 `mock-sandbox/`），并与 `DiagnosticsExporter.exportZip`、存储统计和清理打通。
  - 新增 `Tests/HoyiDiagnosticsTests/M6aMetricKitTests.swift`。

## Non-Goals (Out of Scope)

- 绝不放宽或降级任何硬件安全门禁：固件 `1.1.3`–`1.1.6` 白名单、`0xBFFF` 告警阻断掩码、未知写禁自动重发、`F_FULLFSYNC` marker-first 持久化屏障与 12 门保守休眠策略全部保持守恒。
- 绝不接入任何第三方崩溃/APM/埋点 SDK，绝不联网上传诊断数据，不新增 App Extension、Entitlement 或第 24 组备份偏好。
- 不修改现有 UI 布局、无障碍标识、曲线渲染引擎或 `UITests/`。

## Capabilities

### New Capabilities
- `m6a-ble-resync-and-metrickit`: BLE 实时通知帧边界重同步、萃取中重连有界上行保活（对齐上游 `#381`），以及仅限 Live 沙盒的苹果原生 MetricKit 本地崩溃/卡顿/退出原因诊断采集与导出。

### Modified Capabilities
- （无破坏性修改既有主规格；既有 `HoyiCodec.decode`/`decodeLive`、硬件安全门禁与跨端 23 组备份契约均保持 100% 向后兼容。）

## Impact

- 影响模块：`HoyiProtocol`、`HoyiSession`、`HoyiDiagnostics`、`HoyiApp` 与对应 SwiftPM 单测目标（`HoyiProtocolTests`、`HoyiSessionTests`、`HoyiBluetoothTests`、`HoyiDiagnosticsTests`）。
- 验收范围：离线 SwiftPM 单测、`openspec validate --strict` 与公开安全审计；真实 HOYI 咖啡机 BLE 萃取中重连与 iOS 实机 MetricKit 系统投递须明确标注为待真机验收。
