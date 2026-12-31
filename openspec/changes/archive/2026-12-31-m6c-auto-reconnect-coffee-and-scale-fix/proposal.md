# Proposal: m6c-auto-reconnect-coffee-and-scale-fix

## Why

真机测试反馈「先打开 App，再打开咖啡机，无法自动连接」。经全链路根因定位，存在 4 个叠加缺陷（含电子秤兄弟路径）：
1. **误把所有 `.failed` 当密码认证失败锁死自动重连**：`LiveRuntimeSnapshot` 未透传 `coffeeSession.lastFailure`，导致 `AppShellStore` 在 22 秒关机连接超时（`CoffeeSessionFailure.connect`）后无条件写入 `coffeeAuthFailureAddress`，永久阻断后续自动重连，并在设备连接页误报红底“密码认证失败”。
2. **回退扫描状态泄漏**：当 `CoreBluetoothGattDriver` 走 `live_scan` 路径并发生 22 秒连接超时时，`CentralManagerCoordinator.connectFallbackScanActive` 未被同步停止，导致扫描停留在旧的 `AllowDuplicatesKey: false` 状态。
3. **未连上外设取消连接时 `PeripheralDisconnectTracker` 计数累积**：`CoreBluetoothCentralBackend.disconnect(peripheralID:)` 对 `.connecting` 态外设调用 `cancelPeripheralConnection` 不会触发 iOS `didDisconnectPeripheral`，但仍累加 `pendingLocalCancels`。
4. **前台关机等待盲区过长且回前台不唤醒**：连续 3 次关机超时后退避到 30 秒盲区，且切回前台或兄弟设备连上时不会缩短退避等待。

## What Changes

- **`HoyiSession`**：新增纯决策策略 `CoffeeAutoConnectFailurePolicy`（严格区分 `.auth`、携带新输密码时的 `.protocolTimeout` 与 `.connect`/`.other`/既有密码 `.protocolTimeout`）；为 `AutoConnectRolePolicy` 新增 `unreachableRetryDelayMs`（3 秒前台关机重试间隔）、`recordConnectTimeout(nowMs:)` 与 `requestSoon(nowMs:)`（不绕过 5 分钟手动断开暂停，不破坏既有 `[5s, 15s, 30s]` 失败退避）。
- **`HoyiBluetooth`**：`LiveRuntimeSnapshot` 透传 `coffeeLastFailure: CoffeeSessionFailure?`；`CentralManagerCoordinator` 新增 `syncConnectFallbackScanState()` 并在 `LiveRuntimeBridge` 咖啡机/电子秤进入 `.disconnected`/`.failed` 时异步收口泄漏回退扫描；`CoreBluetoothCentralBackend.disconnect(peripheralID:)` 仅在 `peripheral.state` 为 `.connected`/`.disconnecting` 时记入 `disconnectTracker.recordLocalDisconnect`。
- **`HoyiApp`**：`AppShellStore` 接入 `CoffeeAutoConnectFailurePolicy` 与 `snap.coffeeLastFailure`，区分关机超时（3 秒快速续联且绝不锁 `coffeeAuthFailureAddress`）与真鉴权失败；回前台及兄弟设备连上 `.ready` 时调用 `requestSoon`；`DeviceConnectionView` 仅在真实鉴权失败（`coffeeAuthFailureAddress != nil`）时展示红底密码告警，关机/未达态展示温和等待开机提示。

### Non-Goals / Out-of-Scope

- 绝不修改固件 `1.1.3`–`1.1.6` 白名单、`0xBFFF` 告警掩码、`OutboundWritePolicy`、`F_FULLFSYNC` 屏障、`AutomaticConnectionGate` 安全拦截（萃取/预热/手动扫描/Mock/5 分钟手动断开暂停）或 23 组跨端备份。
- 不新增后台 BLE 持续扫描模式、不改 `Info.plist` 权限、不改 `DeviceSession.classifyFailure` 上游语义。

## Capabilities

### New Capabilities
- `m6c-auto-reconnect-coffee-and-scale-fix`: 区分鉴权失败与关机连接超时的自动重连失败分类、3 秒前台关机快联与回前台/兄弟就绪唤醒、回退扫描与取消计数泄漏修复，以及设备连接页温和状态提示。

### Modified Capabilities
- （无破坏性修改既有主规格；所有现有硬件安全门禁、5 分钟手动断开暂停与 23 组备份 100% 兼容。）

## Impact

- 影响目标：`HoyiSession`、`HoyiBluetooth`、`HoyiApp` 及 `HoyiSessionTests`、`HoyiBluetoothTests`。
- 保持单 Target Universal（`1,2`）自签边界与真机 1 MB 栈深度红线。
