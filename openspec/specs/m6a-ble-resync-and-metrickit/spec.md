# m6a-ble-resync-and-metrickit Specification

## Purpose
规范 OpenHOYI iOS / iPadOS（M6a）的两项底层可靠性能力：对齐上游 PR `#381` 的 BLE 实时咖啡机通知帧边界重同步与萃取中重连上行保活，以及仅限 Live 沙盒的苹果原生 MetricKit 本地崩溃/卡顿/异常退出诊断采集与导出。全部硬件安全门禁与单 Target Universal（iPad + iPhone 18 Pro Max）布局边界保持 100% 守恒；离线单测覆盖协议/状态机/诊断链路，真实硬件 BLE 与实机 MetricKit 系统投递另标注待真机验收。

## Requirements

### Requirement: Live Coffee Notification Boundary Resynchronization
`HoyiProtocol` SHALL 保持 `HoyiCodec.decode(_:)` 与 `HoyiCodec.decodeLive(_:)` 行为 100% 不变，并新增 `LiveDecodeOutcome` 与 `HoyiCodec.decodeLiveResynchronized(_:)`。仅当 `decodeLive(bytes)` 返回 `.unknown` 且 `bytes.count > 13` 时，MUST 扫描 `1...(bytes.count - 13)` 偏移中以 `0x83`/`0x40`/`0x80` 起始的后缀切片（`0x80` 须满足 `count == 13 && slice[1] == 0x08`）；命中首个 `.valid` 帧返回 `resynchronized == true`，否则返回原结果。`DeviceSession` 开启 `trackCoffeeDelivery` 时 MUST 使用该接口并在重同步时记录 `"coffee frame boundary resynchronized"`。

#### Scenario: Truncated tail prefix before 0x80 or 0x83 resynchronizes while invalid suffixes stay unknown
- **GIVEN** 上游实机捕获的带 `005c` 前缀的萃取帧 `005c800808001f3d0382242915415c`、设置帧 `005c8301133d5d0a7d000001db005c` 以及短帧/错校验样本
- **WHEN** 分别调用 `HoyiCodec.decodeLive(_:)` 与 `HoyiCodec.decodeLiveResynchronized(_:)`
- **THEN** `decodeLive` 对前缀污染帧仍返回 `.unknown`；`decodeLiveResynchronized` 将有效带前缀的 `0x80`/`0x83`/`0x40` 解码为 `.valid` 且 `resynchronized == true`，并将错校验、过短或 `slice[1] != 0x08` 的 `0x80` 保持 `.unknown` 与 `resynchronized == false`

### Requirement: Mid-Extraction Reconnect Uplink Preservation Without Weakening Safety Gates
`DeviceSession` SHALL 定义 `extractionSyncUplinkGraceMs = 1_500` 与 `extractionSyncMinFrames = 2`。在 `SYNCHRONIZING` 收到 `.extraction` 帧时 MUST 记录首帧时间并递增帧数；在 `tick()` 超时判定前，若满足帧数 `>= 2` 且已达 `1_500ms` 宽限，MUST 经 `preserveUplinkReady` 切入 `.ready`、置 `downlinkUnresponsive = true`、记录 `"coffee.downlink_unresponsive.uplink_preserved"` 并回放新鲜遥测。期间 MUST 阻断全部控制写与远程休眠，迟到有效 `0x83` 自动清零并保持 FW `1.1.3`–`1.1.6` 与 `0xBFFF` 门禁；零通知仍须在 `10_000ms` 超时失败。

#### Scenario: Mid-extraction reconnect enters uplink-preserved ready while zero-notification sync still times out
- **GIVEN** 咖啡机鉴权写完成后进入 `SYNCHRONIZING`（`preserveUplinkOnSyncTimeout == false`）
- **WHEN** `g=28` 序列在 `10_200`/`10_400`/`11_750` 收到带前缀与正常 `0x80` 帧并在 `12_500` 收到迟到 `0x83`，对比 `g=19` 零通知推进至 `19_999` 与 `20_000`
- **THEN** `g=28` 于 `11_750` 切入 `.ready` 且 `downlinkUnresponsive == true`、阻断控制写并持续流式推送萃取帧，迟到 `0x83` 清除 `downlinkUnresponsive`；`g=19` 在 `19_999` 保持 `SYNCHRONIZING` 并于 `20_000` 以 `"protocol initialization timeout"` 失败

### Requirement: Local MetricKit Crash, Hang, and Exit Diagnostics Ingestion
`HoyiDiagnostics` SHALL 提供纯 Swift 6、平台无关的 `MetricKitDiagnostics`（含 5 类诊断与退出计数 DTO、`MetricKitDiagnosticMapper` 与 `ExitReasonStore` actor）。所有文本字段 MUST 经 `CrashSanitizer.redact` 脱敏且有界；重复投递 MUST 通过持久化 SHA-256 去重集合（上限 256）幂等忽略；`ExitReasonStore` MUST 以 `0o600` 权限及 `F_FULLFSYNC` 原子写落盘至 `crashesDirectory/exit_reasons_v1.json`（上限 100 条 / 64 KiB），并在 `DiagnosticsExporter.exportZip` 输出 `crashes/*.json` 与 `exit-reasons.json`。

#### Scenario: Sanitized MetricKit diagnostics deduplicate idempotently and export into diagnostic ZIP
- **GIVEN** 包含 5 类 MetricKit 诊断、敏感令牌/本机路径文本及非零看门狗/OOM 退出计数的载荷
- **WHEN** 经 `MetricKitDiagnosticMapper`、`ExitReasonStore` 与 `CrashReportStore` 重复落盘两次后调用 `DiagnosticsExporter.exportZip`
- **THEN** 敏感信息全部脱敏，第二次相同指纹投递返回 `false` 零重复写入，且导出 ZIP 包含脱敏 `crashes/*.json` 与非空 `exit-reasons.json`

### Requirement: Live-Only MetricKit Bridge, Single-Target Bounds, and Verification Scope
`HoyiApp` SHALL 通过 `#if canImport(MetricKit)` 封装 `MetricKitBridge` 订阅系统 `MXMetricManager`，单条调用栈树上限 `<= 24 KiB` 且零第三方 SDK、零联网上传、零新增 App Extension 或 Entitlement。`AppShellStore` MUST 仅将 `MetricKitBridge` 绑定至 `StorageSandbox.live` 且严禁写入 `mock-sandbox/`，不改变单 Target Universal（iPad 横屏与 iPhone 18 Pro Max 竖/横屏）布局边界。文档与发布记录 MUST 明确区分离线单测验证与真机 BLE/MetricKit 待实机验收边界。

#### Scenario: MetricKit bridge isolates Live storage from Mock sandbox without altering UI or signing footprint
- **GIVEN** 应用在 Live 与 Mock 沙盒共存的单 Target Universal（iPad + iPhone 18 Pro Max）配置下启动并运行 `AppShellStore.bootstrap()`
- **WHEN** 检查诊断存储绑定、备份排除清单及构建配置
- **THEN** `MetricKitBridge` 仅绑定 Live 沙盒 `CrashReportStore`/`ExitReasonStore` 且永不触碰 `mock-sandbox/`，`crashes/` 不进入跨端备份 ZIP，零新增 Target 或网络上报
