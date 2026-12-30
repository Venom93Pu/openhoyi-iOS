# Tasks: m6a-ble-resync-and-metrickit

## 1. OpenSpec 与架构设计文档
- [x] 1.1 创建 `openspec/changes/m6a-ble-resync-and-metrickit/`（`proposal.md`、`design.md`、`specs/m6a-ble-resync-and-metrickit/spec.md`、`tasks.md`）并编写精炼设计文档 `docs/superpowers/specs/2026-12-31-m6a-ble-resync-and-metrickit-design.md`
- [x] 1.2 运行 `openspec validate m6a-ble-resync-and-metrickit --strict --no-interactive`（0 报错 0 警告）

## 2. Part A — 上游 PR `#381` BLE 帧边界重同步与萃取中重连恢复（`HoyiProtocol` / `HoyiSession`）
- [x] 2.1 在 `Sources/HoyiProtocol/CoffeeDecoder.swift` 新增 `LiveDecodeOutcome` 与 `HoyiCodec.decodeLiveResynchronized(_:)`，保持 `decode(_:)` / `decodeLive(_:)` 100% 不变
- [x] 2.2 在 `Sources/HoyiSession/DeviceSession.swift` 接入 `decodeLiveResynchronized`、`"coffee frame boundary resynchronized"` 诊断、`extractionSyncUplinkGraceMs`/`extractionSyncMinFrames`、`preserveUplinkReady(_:)` 及 `tick()` 提前上行保活路径，保持全部硬件安全门禁与 10 秒零通知超时底线不变
- [x] 2.3 新增 `Tests/HoyiProtocolTests/M6aCoffeeResyncTests.swift`、`Tests/HoyiSessionTests/M6aMidExtractionReconnectTests.swift` 与 `Tests/HoyiBluetoothTests/M6aLiveBridgeResyncTests.swift`，覆盖上游 `#381` 黄金向量、`g=28`/`g=19` 复现及 `LiveRuntimeBridge` 遥测/写阻断与 `TraceStore` 验证
- [x] 2.4 运行 `swift test --filter "HoyiProtocolTests|HoyiSessionTests|HoyiBluetoothTests"` 与 `python3 scripts/audit_public_safety.py --fast` 全绿

## 3. Part B — 苹果原生 MetricKit 本地崩溃/卡顿/退出诊断（`HoyiDiagnostics` / `HoyiApp`）
- [x] 3.1 在 `Sources/HoyiDiagnostics/MetricKitDiagnostics.swift` 实现纯 Swift 6 平台无关 DTO、`MetricKitDiagnosticMapper`（SHA-256 去重与 `CrashSanitizer` 脱敏）与 `ExitReasonStore` actor（`0o600` + `F_FULLFSYNC` 原子写，上限 100 条 / 64 KiB + 256 条去重哈希）
- [x] 3.2 在 `Sources/HoyiApp/Shell/MetricKitBridge.swift` 与 `Sources/HoyiApp/Shell/AppShellStore.swift` 接入仅限 `StorageSandbox.live` 的 `MXMetricManager` 订阅及 `DiagnosticsExporter.exportZip` / 存储统计 / 清理接线
- [x] 3.3 新增 `Tests/HoyiDiagnosticsTests/M6aMetricKitTests.swift` 并通过 `swift test --filter HoyiDiagnosticsTests` 与全量 `swift test`

## 4. 集成验证与归档（Part A + Part B 合流后）
- [x] 4.1 合流后运行 `xcodegen generate`、`openspec validate --all --strict --no-interactive`、全量 `swift test` 及 `xcodebuild` 模拟器构建验证
- [x] 4.2 归档 `openspec archive m6a-ble-resync-and-metrickit --yes` 并确认 `openspec validate --archived --strict --no-interactive` 通过
